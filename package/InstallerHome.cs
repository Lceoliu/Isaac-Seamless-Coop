using System;
using System.Drawing;
using System.IO;
using System.Threading.Tasks;
using System.Windows.Forms;
using Map = System.Collections.Generic.Dictionary<string,object>;

internal sealed class InstallerHome : Form {
    static readonly Color Paper=Color.FromArgb(248,247,242), Ink=Color.FromArgb(40,43,38),
        Quiet=Color.FromArgb(86,91,81), Rule=Color.FromArgb(209,208,198),
        Pine=Color.FromArgb(46,92,66), Rust=Color.FromArgb(154,74,47);
    readonly TextBox path=new TextBox();
    readonly Button install=new Button(), remove=new Button(), browse=new Button(), find=new Button(), pick=new Button(), reset=new Button();
    readonly Button online=new Button();
    OnlineUpdate official;
    readonly Label title=new Label(), summary=new Label(), current=new Label(), bundled=new Label(), gameBuild=new Label(), note=new Label(), indicator=new Label();
    readonly ToolTip tip=new ToolTip();
    readonly Timer delay=new Timer{Interval=500};
    int request=0; bool writing=false, assign=false; string archive=null, state="", lastError=null, verifiedDir=null;
    readonly Label details=new Label();
    static Font F(float size,bool bold=false) { return new Font("Microsoft YaHei UI",size,bold?FontStyle.Bold:FontStyle.Regular,GraphicsUnit.Point); }
    void LabelAt(Label l,string text,int x,int y,int w,int h,Font font,Color fore,Color back) {
        l.Text=text;l.Bounds=new Rectangle(x,y,w,h);l.Font=font;l.ForeColor=fore;l.BackColor=back;
        l.TextAlign=ContentAlignment.MiddleLeft;l.AutoEllipsis=true;l.UseMnemonic=false;Controls.Add(l);
    }
    void Line(int y) { var p=new Panel{BackColor=Rule,Bounds=new Rectangle(28,y,612,1),Anchor=AnchorStyles.Left|AnchorStyles.Top|AnchorStyles.Right};Controls.Add(p); }
    void ButtonAt(Button b,string text,int x,int y,int w,int h,bool primary=false) {
        b.Text=text;b.Font=F(9,primary);b.Bounds=new Rectangle(x,y,w,h);
        b.FlatStyle=FlatStyle.Flat;b.UseVisualStyleBackColor=false;b.FlatAppearance.BorderColor=primary?Pine:Rule;
        b.BackColor=primary?Pine:Paper;b.ForeColor=primary?Color.White:Ink;b.Cursor=Cursors.Hand;Controls.Add(b);
    }
    public InstallerHome() {
        SuspendLayout();Text=Setup.Title;Icon=Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        ClientSize=new Size(668,488);FormBorderStyle=FormBorderStyle.FixedSingle;MaximizeBox=false;
        StartPosition=FormStartPosition.CenterScreen;BackColor=Paper;Font=F(9);
        LabelAt(new Label(),"Seamless Coop     /     安装管理",28,12,590,24,F(9,true),Quiet,Paper);
        LabelAt(indicator,"",28,57,5,36,F(9),Ink,Quiet);
        LabelAt(title,"正在检测安装状态",45,41,592,62,F(24,true),Ink,Paper);
        LabelAt(summary,"正在查找 Steam 游戏目录…",46,101,594,26,F(9),Quiet,Paper);
        Line(144);
        LabelAt(new Label(),"游戏位置",28,158,290,28,F(11,true),Ink,Paper);
        ButtonAt(find,"检测 Steam",484,155,156,32);
        path.Font=new Font("Segoe UI",9,FontStyle.Regular,GraphicsUnit.Point);path.BorderStyle=BorderStyle.FixedSingle;path.Bounds=new Rectangle(28,196,524,29);
        path.AccessibleName="游戏安装目录";Controls.Add(path);ButtonAt(browse,"浏览…",562,193,78,32);
        Line(246);
        LabelAt(new Label(),"游戏版本",28,262,189,23,F(9),Quiet,Paper);
        LabelAt(new Label(),"已装平台版本",225,262,215,23,F(9),Quiet,Paper);
        LabelAt(new Label(),"安装包版本",450,262,190,23,F(9),Quiet,Paper);
        LabelAt(gameBuild,"—",28,285,192,38,F(11,true),Ink,Paper);
        LabelAt(current,"—",225,285,220,38,F(10,true),Ink,Paper);
        LabelAt(bundled,"—",450,285,191,38,F(10,true),Ink,Paper);
        ButtonAt(pick,"选择更新包…",28,342,155,35);
        ButtonAt(reset,"切回内置包",192,342,104,35);reset.Visible=false;
        ButtonAt(online,"在线更新",310,342,109,35);online.Enabled=false;
        tip.SetToolTip(online,"从 GitHub 下载并安装兼容的正式版，保留配置。更新前请退出游戏。");
        online.Click+=async delegate{await UpdateOnline();};
        LabelAt(note,"使用安装器内置版本",427,342,213,35,F(9),Quiet,Paper);note.TextAlign=ContentAlignment.MiddleRight;
        Line(399);
        ButtonAt(remove,"卸载",28,423,78,39);
        LabelAt(details,"查看详情",118,423,110,39,F(9),Rust,Paper);details.Cursor=Cursors.Hand;details.Visible=false;
        ButtonAt(install,"正在检测…",446,418,194,46,true);install.AccessibleName="主要操作";
        install.Enabled=remove.Enabled=false;AcceptButton=null;
        path.TextChanged+=delegate{if(assign)return;InvalidateStatus();delay.Stop();delay.Start();};
        path.KeyDown+=async delegate(object sender,KeyEventArgs e){if(e.KeyCode==Keys.Enter){e.SuppressKeyPress=true;delay.Stop();await RefreshState();}};
        delay.Tick+=async delegate{delay.Stop();await RefreshState();};
        Shown+=async delegate{await Locate();};find.Click+=async delegate{await Locate();};
        browse.Click+=async delegate{
            using(var d=new OpenFileDialog{Title="选择游戏目录中的 isaac-ng.exe",Filter="以撒游戏程序|isaac-ng.exe",FileName="isaac-ng.exe"}){
                if(Directory.Exists(path.Text))d.InitialDirectory=path.Text;
                if(d.ShowDialog(this)==DialogResult.OK){SetPath(Path.GetDirectoryName(d.FileName));await RefreshState();}
            }
        };
        pick.Click+=async delegate{
            using(var d=new OpenFileDialog{Title="选择来源可信的 Seamless Coop 发布 ZIP",Filter="Seamless Coop 发布包 (*.zip)|*.zip"}){
                if(d.ShowDialog(this)!=DialogResult.OK)return;
                official=null;archive=d.FileName;note.Text=Path.GetFileName(archive);tip.SetToolTip(note,archive);reset.Visible=true;await RefreshState();
            }
        };
        reset.Click+=async delegate{archive=null;official=null;reset.Visible=false;note.Text="使用安装器内置版本";tip.SetToolTip(note,null);await RefreshState();};
        install.Click+=async delegate{if(state=="current")await RefreshState();else await Change(false);};remove.Click+=async delegate{await Change(true);};
        details.Click+=delegate{if(lastError!=null)MessageBox.Show(this,lastError,Setup.Title,MessageBoxButtons.OK,MessageBoxIcon.Information);};
        FormClosing+=delegate(object sender,FormClosingEventArgs e){if(writing)e.Cancel=true;};
        AutoScaleDimensions=new SizeF(96,96);AutoScaleMode=AutoScaleMode.Dpi;ResumeLayout(true);
    }
    void SetPath(string value){assign=true;path.Text=value??"";path.SelectionStart=0;assign=false;}
    void ShowState(string main,string sub,Color color){title.Text=main;summary.Text=sub;tip.SetToolTip(summary,sub);indicator.BackColor=color;}
    int InvalidateStatus(){
        online.Enabled=false;
        delay.Stop();verifiedDir=null;lastError=null;details.Visible=false;state="";gameBuild.Text=current.Text="—";
        remove.Enabled=install.Enabled=false;install.Text="正在检测…";ShowState("正在检测安装状态","正在核对游戏版本、安装记录和文件。",Quiet);return ++request;
    }
    bool Active(int id){return !IsDisposed && id==request;}
    void ErrorView(string main,string message,Exception error){
        ShowState(main,message,Rust);lastError=error==null?null:error.Message;details.Visible=lastError!=null;install.Text="暂不可安装";install.Enabled=remove.Enabled=false;
    }
    async Task Locate(){
        int id=InvalidateStatus();ShowState("正在查找游戏","读取 Steam 游戏库与安装记录…",Quiet);
        try{
            var data=Setup.Parse(await Task.Run(()=>Setup.Check("Locate",null,null)));if(!Active(id))return;
            if(archive==null)bundled.Text=Setup.VersionLabel(Setup.M(data,"release"));
            var dir=Setup.S(data,"directory");if(dir==""){SetPath("");ErrorView("未找到 Steam 游戏","请点击「浏览…」选择 isaac-ng.exe，也可以直接粘贴目录。",null);return;}
            SetPath(dir);await RefreshState();
        }catch(Exception ex){if(Active(id))ErrorView("无法检测 Steam","请浏览或粘贴游戏位置。",ex);}
    }
    async Task RefreshState(){
        int id=InvalidateStatus();string chosen=archive, dir=path.Text.Trim().Trim('"');
        if(chosen!=null)bundled.Text="检测中…";
        if(File.Exists(dir) && String.Equals(Path.GetFileName(dir),"isaac-ng.exe",StringComparison.OrdinalIgnoreCase)) {dir=Path.GetDirectoryName(Path.GetFullPath(dir));SetPath(dir);}
        if(!Directory.Exists(dir) || !File.Exists(Path.Combine(dir,"isaac-ng.exe"))){
            ErrorView("请选择游戏目录","此位置没有 isaac-ng.exe。请浏览游戏程序，或重新检测 Steam。",null);return;
        }
        try{
            var trusted=official;
            var data=Setup.Parse(await Task.Run(()=>Setup.Check("Status",dir,chosen,trusted)));if(!Active(id))return;
            verifiedDir=Setup.S(data,"directory"); state=Setup.S(data,"state");
            bool installed=(bool)data["installed"],compatible=(bool)data["gameCompatible"];
            var rel=Setup.M(data,"installedRelease"); var legacy=Setup.S(data,"legacyVersion");
            current.Text=!installed?"未安装":rel!=null?Setup.VersionLabel(rel):legacy!=""?legacy+" · 修订未知":"未记录版本";
            bundled.Text=Setup.VersionLabel(Setup.M(data,"packageRelease"));
            gameBuild.Text=compatible?Setup.S(data,"gameBuild"):"不支持此版本";
            remove.Enabled=installed && state!="other";install.Enabled=compatible;
            online.Enabled=installed && state!="other" && rel!=null;
            if(!compatible){ShowState("游戏版本不兼容",online.Enabled?"请退出游戏并点击「在线更新」，或选择兼容的安装包。":"此版本不在安装包的支持范围内；不会写入游戏目录。",Rust);
                lastError=Setup.S(data,"detail");details.Visible=true;install.Text="暂不可安装";return;}
            switch(state){
            case "absent": ShowState("尚未安装","已找到兼容的游戏。关闭游戏后即可安装。",Quiet);install.Text="安装 Seamless Coop";break;
            case "current":ShowState("已安装","已安装的版本与所选安装包一致，平台文件校验通过。",Pine);install.Text="重新检查";break;
            case "update":ShowState("有可用更新","已安装的版本低于所选安装包。更新时保留用户配置。",Pine);install.Text="更新到此版本";break;
            case "repair":ShowState("安装需要修复","部分安装文件或记录缺失，可以使用所选安装包修复。",Rust);install.Text="修复安装";break;
            case "unversioned":ShowState("检测到旧格式安装","旧记录未注明产品修订号，无法判断版本先后。",Rust);install.Text="更换为此版本";break;
            case "newer":ShowState("已安装更高版本","不会降级。可选择更新的发布 ZIP 重新比较。",Pine);install.Text="不允许降级";install.Enabled=false;break;
            case "other":ShowState("其他产品已安装","请使用对应的卸载器移除现有产品，再安装此版本。",Rust);install.Text="暂不可安装";install.Enabled=false;break;
            default:ShowState("检测到文件冲突","已有加载器或平台文件不属于此安装记录，不会覆盖。",Rust);install.Text="暂不可安装";install.Enabled=false;break;
            }
        }catch(Exception ex){if(Active(id)){if(chosen!=null)bundled.Text="无法识别";ErrorView("无法完成检测","请检查所选目录或更新包；可点击「查看详情」。",ex);}}
    }
    async Task UpdateOnline(){
        if(writing || verifiedDir==null)return;
        string dir=verifiedDir;
        writing=true;delay.Stop();++request;
        path.Enabled=browse.Enabled=find.Enabled=pick.Enabled=reset.Enabled=online.Enabled=remove.Enabled=install.Enabled=false;
        ShowState("正在检查并更新","正在核对 GitHub 正式版、游戏版本和更新包…",Quiet);
        try{
            string message;
            try{
                var release=await Task.Run(()=>OnlineUpdate.Latest());
                message=await Task.Run(()=>release.Apply(dir));
                if(release.Installed){
                    archive=null;official=release;reset.Visible=true;
                    note.Text="GitHub 正式版 v"+release.Version;tip.SetToolTip(note,null);
                }
            }catch(Exception e){message="无法在线更新："+e.Message;}
            await RefreshState();
            MessageBox.Show(this,message,Setup.Title,MessageBoxButtons.OK,MessageBoxIcon.Information);
        }finally{writing=false;path.Enabled=browse.Enabled=find.Enabled=pick.Enabled=reset.Enabled=true;}
    }
    async Task Change(bool uninstall){
        string dir=verifiedDir,selected=archive;if(writing || dir==null)return;
        if(uninstall || selected!=null || state=="unversioned"){
            string prompt=uninstall?"卸载此目录中的 Seamless Coop？配置和存档将保留。":
                "确认将此目录更换为所选版本？请仅安装来源可信的发布包。";
            if(MessageBox.Show(this,prompt+"\n\n"+dir,Setup.Title,MessageBoxButtons.OKCancel,MessageBoxIcon.Question)!=DialogResult.OK)return;
        }
        writing=true;delay.Stop();++request;
        path.Enabled=browse.Enabled=find.Enabled=pick.Enabled=reset.Enabled=online.Enabled=remove.Enabled=install.Enabled=false;
        ShowState(uninstall?"正在卸载":"正在写入平台文件",dir,Quiet);
        Exception failure=null;
        try{
            try{await Task.Run(()=>Setup.Check(uninstall?"Uninstall":"Install",dir,selected,uninstall?null:official));}catch(Exception ex){failure=ex;}
            await RefreshState();if(failure!=null)MessageBox.Show(this,failure.Message,Setup.Title,MessageBoxButtons.OK,MessageBoxIcon.Error);
        }
        finally{writing=false;path.Enabled=browse.Enabled=find.Enabled=pick.Enabled=reset.Enabled=true;}
    }
    protected override void Dispose(bool disposing){if(disposing){delay.Dispose();tip.Dispose();}base.Dispose(disposing);}
}
