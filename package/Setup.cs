// Windows offline installer host. Keep all writes in the existing install.ps1 transaction.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Text;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Map = System.Collections.Generic.Dictionary<string, object>;

[assembly: AssemblyTitle("Seamless Coop 安装管理器")]
[assembly: AssemblyProduct("Seamless Coop")]
[assembly: AssemblyFileVersion("2.0.0.0")]

internal static class Setup {
    internal const string Title = "Seamless Coop 安装管理器";
    internal static Map Parse(string json) { return new JavaScriptSerializer().Deserialize<Map>(json); }
    internal static string S(Map obj, string k) { return obj != null && obj.ContainsKey(k) ? Convert.ToString(obj[k], CultureInfo.InvariantCulture) : ""; }
    internal static Map M(Map obj, string k) { return obj != null && obj.ContainsKey(k) ? obj[k] as Map : null; }
    internal static string VersionLabel(Map r) { return r == null ? "—" : "v" + S(r,"version") + "  (build " + S(r,"revision") + ")"; }
    static readonly UTF8Encoding Utf8 = new UTF8Encoding(false);
    static Map FromFile(string file) { return Parse(File.ReadAllText(file, Utf8)); }
    static void WriteJson(string file, Map value) { File.WriteAllText(file,new JavaScriptSerializer().Serialize(value),Utf8); }
    static ZipArchiveEntry Entry(ZipArchive zip, string name, int limit) {
        var entry = zip.GetEntry(name);
        if (entry == null || entry.Length > limit) throw new InvalidDataException("更新包文件缺失或过大：" + name);
        return entry;
    }
    static Map JsonEntry(ZipArchive zip,string name) {
        using(var s=new StreamReader(Entry(zip,name,65536).Open(),Utf8)) return Parse(s.ReadToEnd());
    }

    // An external ZIP supplies three explicitly named DLLs, not a shell script, checker, or paths.
    // A change of loader ABI / game profile requires the new full installer.
    static void LoadUpdate(string dir, string archive) {
        string indexPath=Path.Combine(dir,"payload.json");
        Map embed=FromFile(indexPath);
        using(var z=ZipFile.OpenRead(archive)) {
            var roots=z.Entries.Where(e=>e.Name=="payload.json" && e.FullName.Split('/').Length<=2).ToArray();
            if(roots.Length!=1) throw new InvalidDataException("请选择完整的 Seamless Coop 发布 ZIP。");
            string prefix=roots[0].FullName.Substring(0,roots[0].FullName.Length-"payload.json".Length);
            var index=JsonEntry(z,prefix+"payload.json"); var rel=M(index,"release"); var wanted=M(embed,"release");
            Version ver; int revision;
            if(S(index,"format")!="3" || rel==null || S(rel,"product")!=S(wanted,"product") ||
               !Version.TryParse(S(rel,"version"),out ver) || !int.TryParse(S(rel,"revision"),out revision) || revision<0)
                throw new InvalidDataException("不支持此更新包。请选择同一产品、带版本清单的官方发布 ZIP。");
            var files=M(index,"files");
            if(files==null || files.Count!=3) throw new InvalidDataException("更新包文件清单不完整。");
            Entry(z,prefix+"winmm.dll",32<<20).ExtractToFile(Path.Combine(dir,"winmm.dll"),true);
            foreach(string ed in new[]{"repentance","repentance_plus"}) {
                string sub="backends/"+ed+"/", manifest=sub+"payload.json", dll=sub+"isaac_lan_probe.dll";
                var from=JsonEntry(z,prefix+manifest); string path=Path.Combine(dir,manifest); var trusted=FromFile(path); var binary=M(from,"files");
                if(S(from,"backend")!=ed || S(from,"game_build")!=S(trusted,"game_build") || S(from,"loader_abi")!=S(trusted,"loader_abi"))
                    throw new InvalidDataException("游戏支持范围或加载器已变更，请使用此版本的完整安装器。");
                if(S(from,"extension_version")!=S(rel,"version") || S(binary,"winmm.dll")!=S(files,"winmm.dll") ||
                    S(binary,"isaac_lan_probe.dll")!=S(files,"isaac-lan/"+dll))
                    throw new InvalidDataException("更新包版本或文件清单不一致。");
                Entry(z,prefix+dll,64<<20).ExtractToFile(Path.Combine(dir,dll),true);
                trusted["extension_version"]=S(rel,"version");
                M(trusted,"files")["winmm.dll"]=S(files,"winmm.dll");
                M(trusted,"files")["isaac_lan_probe.dll"]=S(binary,"isaac_lan_probe.dll"); WriteJson(path,trusted);
            }
            embed["embedded"]=new Map{{"files",embed["files"]},{"release",wanted}};
            embed["files"]=files; embed["release"]=rel; WriteJson(indexPath,embed);
        }
    }

    internal static int Run(string mode, string game, string archive, out string output, OnlineUpdate online=null) {
        string tmp=Directory.CreateDirectory(Path.Combine(Path.GetTempPath(),"Seamless-Coop-"+Guid.NewGuid().ToString("N"))).FullName;
        try {
            using(var payload=Assembly.GetExecutingAssembly().GetManifestResourceStream("Payload.zip"))
            using(var zip=new ZipArchive(payload,ZipArchiveMode.Read)) {
                foreach(var entry in zip.Entries) {
                    string path=Path.GetFullPath(Path.Combine(tmp,entry.FullName));
                    if(!path.StartsWith(tmp+Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException(entry.FullName);
                    Directory.CreateDirectory(Path.GetDirectoryName(path)); if(entry.Name.Length>0) entry.ExtractToFile(path);
                }
            }
            var scripts=Directory.GetFiles(tmp,"install.ps1",SearchOption.AllDirectories);
            if(scripts.Length!=1) throw new InvalidDataException("安装器内容不完整。");
            if(online!=null) online.Stage(Path.GetDirectoryName(scripts[0]));
            else if(archive!=null && mode!="Uninstall") LoadUpdate(Path.GetDirectoryName(scripts[0]),archive);
            string args="-NoLogo -NoProfile -NonInteractive -STA -ExecutionPolicy Bypass -File \""+scripts[0]+"\" -Mode "+mode;
            if(game!=null) args+=" -GameDirectory \""+Path.Combine(Path.GetFullPath(game),".")+"\"";
            var info=new ProcessStartInfo(Path.Combine(Environment.SystemDirectory,@"WindowsPowerShell\v1.0\powershell.exe"),args);
            info.UseShellExecute=false; info.CreateNoWindow=true; info.RedirectStandardError=info.RedirectStandardOutput=true;
            info.StandardOutputEncoding=info.StandardErrorEncoding=Utf8;
            using(var child=Process.Start(info)) {
                var stdout=child.StandardOutput.ReadToEndAsync(); var stderr=child.StandardError.ReadToEndAsync(); child.WaitForExit();
                output=(stdout.Result+stderr.Result).Trim(); return child.ExitCode;
            }
        } finally { Directory.Delete(tmp,true); }
    }
    internal static string Check(string mode,string path,string archive,OnlineUpdate online=null) {
        string output; if(Run(mode,path,archive,out output,online)!=0) throw new InvalidOperationException(output);
        return output;
    }
    [STAThread] static int Main(string[] args) {
        try {
            if(args.Length==0) {
                Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false);
                using(var form=new InstallerHome()) Application.Run(form); return 0;
            }
            if(args.Length==1 && args[0]=="--check-update"){
                Console.WriteLine(OnlineUpdate.Latest().Version);return 0;
            }
            if(args.Length==3 && args[0]=="--update" && args[1]=="--game-dir"){
                using(var writer=new StreamWriter(Console.OpenStandardOutput(),Utf8))
                    writer.WriteLine(OnlineUpdate.Latest().Apply(args[2]));
                return 0;
            }
            string mode=args[0]=="--detect"?"Locate":args[0]=="--status"?"Status":args[0]=="--install"?"Install":args[0]=="--uninstall"?"Uninstall":null;
            bool detect=mode=="Locate" && args.Length==1;
            if(mode==null || (!detect && (mode=="Locate" || (args.Length!=3 && args.Length!=5) || args[1]!="--game-dir" ||
                                       (args.Length==5 && args[3]!="--package")))) {
                Console.Error.WriteLine("Usage: Setup.exe --detect | --check-update | --update --game-dir PATH | --install|--uninstall|--status --game-dir PATH [--package RELEASE.zip]"); return 2;
            }
            string log; int rc=Run(mode,detect?null:args[2],args.Length==5?args[4]:null,out log);
            using(var writer=new StreamWriter(Console.OpenStandardOutput(),Utf8)) writer.WriteLine(log); return rc;
        } catch(Exception e) {
            if(args.Length==0) MessageBox.Show(e.Message,Title); else using(var writer=new StreamWriter(Console.OpenStandardError(),Utf8)) writer.WriteLine(e.Message);
            return 1;
        }
    }
}
