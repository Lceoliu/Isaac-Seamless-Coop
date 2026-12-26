// Explicit update from the stable GitHub release. No URL overrides or remote installer scripts.
using System;
using System.Collections;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Map = System.Collections.Generic.Dictionary<string,object>;

internal sealed class OnlineUpdate {
    const string Product = "Isaac-Seamless-Coop";
    const string Repo = "Lceoliu/" + Product;
    const int Limit = 64 << 20;
    internal readonly Version Version;
    readonly string stem, digest;
    readonly int size;
    readonly long assetId;
    byte[] payload;
    internal bool Installed { get; private set; }

    OnlineUpdate(Version version, string stem, string digest, int size, long assetId) {
        this.Version = version; this.stem = stem; this.digest = digest; this.size = size;
        this.assetId = assetId;
    }

    static byte[] Read(string url, int cap, bool binary=false) {
        // Retry a dropped connection once, from byte zero. Never retry or bypass
        // HTTP errors, release selection, or an integrity / compatibility failure.
        try { return Fetch(url,cap,binary); }
        catch (WebException e) {
            if (e.Response != null || (e.Status != WebExceptionStatus.ConnectionClosed &&
                e.Status != WebExceptionStatus.KeepAliveFailure && e.Status != WebExceptionStatus.ReceiveFailure &&
                e.Status != WebExceptionStatus.SendFailure && e.Status != WebExceptionStatus.ConnectFailure))
                throw;
            System.Diagnostics.Trace.WriteLine(e.Message);
        }
        catch (IOException e) { System.Diagnostics.Trace.WriteLine(e.Message); }
        return Fetch(url,cap,binary);
    }

    static byte[] Fetch(string url, int cap, bool binary) {
        ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
        for (int i = 0; i < 4; i++) {
            var uri = new Uri(url);
            if (uri.Scheme != "https" || !uri.IsDefaultPort ||
                !(uri.Host == "api.github.com" || uri.Host == "github.com" ||
                  uri.Host == "release-assets.githubusercontent.com" || uri.Host == "objects.githubusercontent.com"))
                throw new InvalidDataException("更新链接未指向 GitHub。");
            var req = (HttpWebRequest)WebRequest.Create(uri);
            req.UserAgent = "Isaac-Seamless-Coop-Setup";
            req.Accept = binary ? "application/octet-stream" : "application/vnd.github+json";
            req.AllowAutoRedirect = false;
            req.KeepAlive = false;
            req.Timeout = req.ReadWriteTimeout = 30000;
            using (var response = (HttpWebResponse)req.GetResponse()) {
                if ((int)response.StatusCode >= 300 && (int)response.StatusCode < 400) {
                    url = new Uri(uri, response.Headers["Location"]).AbsoluteUri;
                    continue;
                }
                if (response.StatusCode != HttpStatusCode.OK || response.ContentLength > cap)
                    throw new InvalidDataException("更新响应无效。");
                using (var source = response.GetResponseStream())
                using (var buffer = new MemoryStream()) {
                    var block = new byte[65536]; int n;
                    while ((n = source.Read(block, 0, block.Length)) > 0) {
                        if (buffer.Length + n > cap) throw new InvalidDataException("更新文件超过大小限制。");
                        buffer.Write(block, 0, n);
                    }
                    return buffer.ToArray();
                }
            }
        }
        throw new InvalidDataException("更新链接重定向次数过多。");
    }

    internal static OnlineUpdate Latest() {
        var json = Read("https://api.github.com/repos/" + Repo + "/releases/latest", 1 << 20);
        return Parse(Setup.Parse(Encoding.UTF8.GetString(json)));
    }

    internal static OnlineUpdate Parse(Map release) {
        string tag = Setup.S(release,"tag_name");
        if (!Object.Equals(release["prerelease"],false) || !Object.Equals(release["draft"],false) ||
            !Regex.IsMatch(tag, @"\Av[0-9]+\.[0-9]+\.[0-9]+\z"))
            throw new InvalidDataException("不是正式发布版本。");
        string stem = Product + "-" + tag + "-windows-x86";
        foreach (Map asset in (IEnumerable)release["assets"]) {
            if (Setup.S(asset,"name") != stem + ".zip") continue;
            string digest = Setup.S(asset,"digest"); int size; long id;
            if (!long.TryParse(Setup.S(asset,"id"),out id) || id <= 0)
                throw new InvalidDataException("正式包编号无效。");
            if (!Regex.IsMatch(digest, @"\Asha256:[0-9a-f]{64}\z") ||
                !int.TryParse(Setup.S(asset,"size"),out size) || size <= 0 || size > Limit)
                throw new InvalidDataException("正式包缺少有效的 GitHub 校验信息。");
            return new OnlineUpdate(new Version(tag.Substring(1)),stem,digest.Substring(7),size,id);
        }
        throw new InvalidDataException("正式版未提供 Windows x86 更新包。");
    }

    internal void Verify(byte[] data) {
        using (var sha = SHA256.Create()) {
            if (data.Length != size || BitConverter.ToString(sha.ComputeHash(data)).Replace("-","").ToLowerInvariant() != digest)
                throw new InvalidDataException("更新包校验失败，未修改游戏。");
        }
        payload = data;
    }

    // Only the files used by our local install.ps1 are admitted. Local --package stays restricted.
    internal void Stage(string dir) {
        using (var zip = new ZipArchive(new MemoryStream(payload,false),ZipArchiveMode.Read)) {
            Action<string,int> extract = (name,limit) => {
                var e = zip.GetEntry(stem + "/" + name);
                if (e == null || e.Length > limit) throw new InvalidDataException("更新包文件异常：" + name);
                e.ExtractToFile(Path.Combine(dir,name),true);
            };
            extract("payload.json",65536);
            var index = Setup.Parse(File.ReadAllText(Path.Combine(dir,"payload.json")));
            var rel = Setup.M(index,"release");
            if (Setup.S(index,"format") != "3" || Setup.S(rel,"product") != Product ||
                Setup.S(rel,"version") != Version.ToString())
                throw new InvalidDataException("正式包产品、版本或格式不匹配，请下载完整安装器。");
            extract("winmm.dll",32<<20);
            foreach (string ed in new[]{"repentance","repentance_plus"}) {
                string sub = "backends/" + ed + "/";
                extract(sub+"payload.json",65536);
                extract(sub+"isaac_lan_check.exe",32<<20);
                extract(sub+"isaac_lan_probe.dll",32<<20);
            }
        }
    }

    internal string Apply(string game) {
        var local = Setup.Parse(Setup.Check("Status",game,null));
        var installed = Setup.M(local,"installedRelease");
        if (!Object.Equals(local["installed"],true) || Setup.S(installed,"product") != Product)
            throw new InvalidOperationException("请选择已安装 Seamless Coop 的游戏目录。");
        if (new Version(Setup.S(installed,"version")) >= Version)
            return "已安装最新或更高版本，未修改游戏。";

        if (payload == null)
            Verify(Read("https://api.github.com/repos/" + Repo + "/releases/assets/" + assetId,size,true));
        var status = Setup.Parse(Setup.Check("Status",game,null,this));
        if (!Object.Equals(status["gameCompatible"],true))
            return "最新版本 v" + Version + " 仍不支持当前游戏。未修改安装，请先使用原版。";
        if (Setup.S(status,"state") != "update")
            throw new InvalidOperationException("安装状态已变化，请重新检查。");
        Setup.Check("Install",game,null,this);
        var result = Setup.Parse(Setup.Check("Status",game,null,this));
        if (Setup.S(result,"state") != "current") throw new InvalidOperationException("更新后验证失败，请重新检查。");
        Installed = true;
        return "已更新至 v" + Version + "。请从 Steam 启动游戏。";
    }
}
