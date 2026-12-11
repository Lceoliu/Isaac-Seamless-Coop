-- Idle Online menu; all connection actions use Seamless Coop's normal session commands.
-- Coordinates use the native menu's 480 x 270 reference canvas.
local M, s = {}, {tab=1, focus="rooms", mode=1, modPage=1, roomPage=1, source=1, filter=1, selected=nil}
local N, cfg, paper, block, head, colors
local function tr(zh,en) return s.lang=="en" and en or zh end
local function splitLines(v) local out={} for l in (v.."\n"):gmatch("([^\r\n]+)") do out[#out+1]=l end return out end
local function sprite(path,anim)
    local v=Sprite(); v:Load("gfx/ui/"..path..".anm2",true); v:SetFrame(anim,0); return v
end
local function init()
    if N then return end
    N=_IsaacLan; cfg=N.netfix
    local prefs=cfg.online_file("prefs")
    s.lang=prefs:match("lang=(en)") or "zh"; s.ping=not prefs:find("ping=0",1,true)
    s.servers={}
    for _,line in ipairs(splitLines(cfg.online_file("servers"))) do
        local label,address,mode=line:match("^([^\t]+)\t([^\t]+)\t?(.*)$")
        if address then s.servers[#s.servers+1]={name=label,id=address,src="ip",mode=mode} end
    end
    paper=sprite("main menu/seedunlockpaper","Idle")
    head=sprite("main menu/characterportraits","01_Isaac")
    block=sprite("bossoverlay_whiteout","Fade"); block:SetFrame("Fade",15)
    colors={ink=KColor(.17,.12,.12,1),dim=KColor(.36,.29,.28,1),red=KColor(.47,.12,.11,1),
        light=KColor(.94,.85,.75,1), muted=KColor(.68,.60,.54,1)}
end
local function savePrefs() assert(cfg.online_file("prefs","lang="..s.lang.."\nping="..(s.ping and "1" or "0").."\n"),"Cannot write Online preferences") end
local function mods()
    s.mods,s.modsOn=cfg.online_mods(); table.sort(s.mods,function(a,b)return a.name:lower()<b.name:lower()end)
end
local function turn(i)
    s.tab=(i-1)%3+1; s.focus="tab"..s.tab; s.note=nil
    if s.tab==2 then mods() end
end
function M.back()
    if s.edit then N.menu_text_end();s.edit=nil;s.pop=nil;s.note=nil;return true end
    if s.pop then s.pop=nil;s.note=nil;return true end
    return false
end
function M.open() s.tab=1;s.focus="rooms";s.edit=nil;s.pop=nil;s.note=nil;s.lastClick=nil;s.browsed=false;s.lastLoaded=false end
local function drawPaper(origin,x,y,w,h)
    paper.Scale=Vector(w/256,h/128);paper:RenderLayer(0,origin+Vector(x+w/2,y+h/2))
end
local function drawFace(origin,anim,x,y,k)
    head:SetFrame(anim,0);head.Scale=Vector(k,k);head:Render(origin+Vector(x,y))
end
local function box(origin,x,y,w,h,c)
    block.Scale=Vector(w/480,h/270);block.Color=Color(0,0,0,1,c[1]-1,c[2]-1,c[3]-1);block:Render(origin+Vector(x,y))
end
local rule={.64,.55,.52};local selected={.79,.68,.63};local danger={.47,.18,.15}
local function run(ui,action,value,leave)
    local ok,reason=pcall(_IsaacLanCommand,action,value or "")
    if not ok then s.note=tostring(reason):gsub("^.-:%d+: ","");return false end
    s.note=nil;if leave then ui.page,ui.selection=leave,1;s.pop=nil;s.edit=nil end;return true
end
local function listRooms(status)
    local out={}
    local function push(r)
        if (s.source==1 or s.source==(r.src=="ip" and 2 or 3))
            and (s.filter==1 or (s.filter==2 and r.mode=="coop"))
            and (not s.friends or (r.src=="steam" and r.friendHost))
            and (not s.joinable or (r.known and r.players < r.limit)) then out[#out+1]=r end
    end
    for _,r in ipairs(s.servers) do push(r) end
    if status.steamAvailable then
        for _,r in ipairs(N.net_steam_list()) do push({id=r.id,name=r.name,src="steam",known=true,mode=r.mode,friendHost=r.friendHost,players=r.players,limit=r.limit,ping=r.pingMs}) end
    end
    return out
end
function M.render(ui,status,assets,origin,text,hit,key,clicked,moved,typed,endpoint)
    init()
    local C=colors
    local function T(v,x,y,size,col,w) text(v,x,y,size or 10,col or C.ink,w) end
    local controls={}
    local modal=s.pop~=nil
    if not modal and key==0 then
        if Input.IsButtonTriggered(Keyboard.KEY_E,0) then key=69 elseif Input.IsButtonTriggered(Keyboard.KEY_Q,0) then key=81 end
    end
    local function button(id,label,x,y,w,h,act,enabled,chosen,style)
        local disabled=enabled==false;local hot=s.focus==id
        if not disabled then controls[#controls+1]={id=id,x=x,y=y,w=w,h=h,act=act} end
        if style=="main" then box(origin,x,y,w,h,danger)
        elseif chosen or hot then box(origin,x,y,w,h,selected)
        elseif style=="line" then box(origin,x,y+h-1,w,1,rule) end
        if hot then box(origin,x,y,1.5,h,danger) end
        T(label,x+4,y+1,10,style=="main" and C.light or disabled and C.dim or chosen and C.red or C.ink,w-8)
    end
    local keep=true
    local function refresh()
        if status.steamAvailable and not status.steamBusy then run(ui,"steam_browse");s.browsed=true end
    end
    if not s.browsed and status.steamAvailable and not status.steamBusy then refresh() end
    drawPaper(origin,-7,5,385,260)
    T("ONLINE",11,0,16,C.light,69);T(cfg.product_name,91,5,10,C.muted,120)
    local labels={tr("联机大厅","Lobby"),tr("联机 Mod 与玩法","Mods & modes"),tr("联机设置","Settings")}
    for i=1,3 do
        local x=16+(i-1)*108
        button("tab"..i,labels[i],x,33,101,16,function()turn(i)end,true,s.tab==i)
        if i==s.tab then box(origin,x,49,94,2,danger) end
    end
    box(origin,16,51,339,1,rule)
    drawPaper(origin,375,91,101,77)
    drawFace(origin,"15_Apollyon",426,117,.69);drawFace(origin,"01_Isaac",404,138,.74);drawFace(origin,"06_Bluebaby",449,138,.74)
    T(string.format("%02d / 03",s.tab),394,52,10,C.muted,70)
    T(cfg.product_name,377,214,12,C.light,97);T(cfg.display_version,378,231,10,C.muted,96)
    button("back",tr("返回","Back"),427,3,48,15,function()keep=false end,true,false,"main")
    if not s.lastLoaded then s.last,s.lastName=cfg.last_server();s.lastLoaded=true end
    local last,name=s.last,s.lastName
    local function join(r)
        if r and run(ui,r.src=="steam" and "steam_join" or "join",r.id,"lan") then
            if r.src=="ip" then local h,p=endpoint.parse(r.id);if h then N.menu_connection_save(h,p);ui.ip,ui.port=h,tostring(p) end end
        end
    end
    local function openIP(kind)
        s.pop=kind;s.edit=true;s.note=nil;s.focus="accept"
        s.address=kind=="add" and "" or (ui.ip~="" and endpoint.format(ui.ip,ui.port) or "")
        N.menu_text_begin(s.address,"ip")
    end
    if s.tab==1 then
        box(origin,202,61,1,174,rule)
        local rooms=listRooms(status)
        local function rowId(r) return r.src..":"..r.id end
        local chosen
        for _,r in ipairs(rooms) do if s.selected==rowId(r) then chosen=r;break end end
        if not chosen then chosen=rooms[1];s.selected=chosen and rowId(chosen) end
        T(tr("房间列表","Rooms"),17,56,12)
        button("refresh",status.steamBusy and "…" or tr("刷新","Refresh"),153,58,45,13,refresh,not status.steamBusy)
        local y=76
        if last then button("recent",tr("继续：","Last: ")..((name and name~="") and name or last),16,y,182,13,function()join({src="ip",id=last})end,true,false,"line");y=y+16 end
        local pages=math.max(1,math.ceil(#rooms/4));s.roomPage=math.min(s.roomPage,pages)
        local group
        for i=(s.roomPage-1)*4+1,math.min(s.roomPage*4,#rooms) do
            local r=rooms[i]; if group~=r.src then group=r.src;T(group=="ip" and tr("已配置服务器","Saved servers") or tr("Steam 公开房间","Public Steam rooms"),19,y,10,C.dim,175);y=y+12 end
            local id=rowId(r)
            button(id,r.name,16,y,181,16,function(mouse)
                local at=Isaac.GetTime()
                if (not mouse and s.selected==id) or (mouse and s.lastClick==id and at-(s.lastAt or 0)<400) then join(r) end
                s.selected=id;s.lastClick=id;s.lastAt=at
            end,true,s.selected==id)
            local meta=r.known and (r.players.."/"..r.limit) or tr("未探测","Not probed")
            if r.mode=="coop" then meta=meta.."   "..tr("普通合作","Co-op") end
            if s.ping and r.ping then meta=meta.."  ~"..r.ping.." ms" end
            T(meta,22,y+15,10,C.dim,164);y=y+27
        end
        if #rooms==0 then T(tr("没有可列出的房间","No listed rooms"),19,y+7,10,C.dim,173) end
        if pages>1 then button("roomPrev","<",15,222,24,14,function()s.roomPage=math.max(1,s.roomPage-1)end);button("roomNext",s.roomPage.."/"..pages.." >",45,222,54,14,function()s.roomPage=math.min(pages,s.roomPage+1)end) end
        T(tr("筛选房间","Filters"),211,56,12)
        button("source",({tr("来源：全部","Source: all"),tr("来源：服务器","Source: servers"),"Steam"})[s.source],209,76,145,15,function()s.source=s.source%3+1;s.roomPage=1 end,true,false,"line")
        button("type",({tr("玩法：全部","Mode: all"),tr("普通合作","Co-op")})[s.filter],209,94,145,15,function()s.filter=s.filter%2+1;s.roomPage=1 end,true,false,"line")
        button("joinable",(s.joinable and "[x] " or "[ ] ")..tr("只看可加入","Joinable only"),209,113,145,15,function()s.joinable=not s.joinable end)
        button("friends",(s.friends and "[x] " or "[ ] ")..tr("只看好友的 Steam 房","Steam friends only"),209,130,145,15,function()s.friends=not s.friends;s.roomPage=1 end,status.steamAvailable)
        button("join",tr("加入所选房间","Join selected room"),209,153,145,16,function()join(chosen)end,chosen~=nil,false,chosen and "main" or "line")
        button("direct",tr("通过IP加入","Join by IP"),209,173,145,16,function()openIP("connect")end,true,false,"line")
        button("host",tr("本机开房","Host locally"),209,194,145,15,function()run(ui,"host",ui.port,"lan")end,true,false,"line")
        button("steam",tr("创建 Steam 房间","Create Steam room"),209,213,145,15,function()run(ui,"steam_create",nil,"steam")end,status.steamAvailable and not status.steamBusy,false,"line")
    elseif s.tab==2 then
        if not s.mods then mods() end
        box(origin,185,61,1,174,rule)
        T(tr("已启用 Mod","Enabled mods").."  "..#s.mods,17,57,12,C.ink,161)
        T(tr("玩法选择","Game modes"),194,57,12)
        local pages=math.max(1,math.ceil(#s.mods/8));s.modPage=math.min(s.modPage,pages)
        for i=(s.modPage-1)*8+1,math.min(s.modPage*8,#s.mods) do
            local m=s.mods[i];local y=81+(i-1)%8*16
            T(m.name,18,y,10,C.ink,124);T(m.version,145,y,10,C.dim,33)
        end
        if #s.mods==0 then T(s.modsOn and tr("没有启用的 Mod","No enabled mods") or tr("原版 Mod 总开关已关闭","Mods are turned off"),18,85,10,C.dim,161) end
        if pages>1 then button("modPrev","<",18,216,25,14,function()s.modPage=math.max(1,s.modPage-1)end);button("modNext",s.modPage.."/"..pages.." >",50,216,60,14,function()s.modPage=math.min(pages,s.modPage+1)end) end
        local names={tr("普通合作","Co-op"),tr("官方联机","Official Online")}
        for i=1,2 do local y=78+(i-1)*27
            button("mode"..i,names[i],193,y,162,23,function()s.mode=i end,i~=2 or N.menu_official~=nil,s.mode==i,"line")
            drawFace(origin,({"01_Isaac","03_Cain"})[i],343,y+10,.42)
        end
        local desc={tr("同层探索，随时汇合。","Explore apart or fight together."),tr("返回游戏原版 Online 菜单。","Use the original Online menu.")}
        T(desc[s.mode],197,164,10,C.dim,157)
        if s.mode==2 then
            button("official",tr("打开官方联机","Open official Online"),193,206,161,17,function()if run(ui,"close") then N.menu_official();keep=false end end,N.menu_official~=nil,false,"main")
        else
            button("browseMode",tr("查看该玩法房间","Browse these rooms"),193,190,161,16,function()s.filter=s.mode+1;s.source=1;s.roomPage=1;turn(1)end,true,false,"line")
            button("hostMode",tr("用此玩法开房","Host this mode"),193,211,161,16,function()run(ui,"host",ui.port,"lan")end,true,false,"main")
        end
    else
        box(origin,201,61,1,174,rule)
        T(tr("本机显示","Display"),17,58,12)
        button("language",tr("界面语言：简体中文","Language: English"),16,79,178,17,function()s.lang=s.lang=="zh" and "en" or "zh";savePrefs()end,true,false,"line")
        button("ping",(s.ping and "[x] " or "[ ] ")..tr("显示房间延迟","Show room latency"),16,100,178,17,function()s.ping=not s.ping;savePrefs()end,true,false,"line")
        T(tr("我的服务器","Saved servers").."  "..#s.servers,17,132,12)
        if s.servers[1] then T(s.servers[#s.servers].name,18,150,10,C.dim,175) end
        button("add",tr("+ 添加地址","+ Add address"),16,171,178,16,function()openIP("add")end,true,false,"line")
        T(tr("连接记录","Connection history"),210,58,12)
        T(last and ((name and name~="") and name or last) or tr("尚无上次连接","No recent connection"),211,82,10,C.dim,145)
        button("diag",tr("线路延迟对照","Compare latency"),209,171,145,16,function()s.pop="diag";s.focus="dismiss"end,true,false,"line")
    end
    if modal then
        controls={};drawPaper(origin,75,72,320,123)
        if s.pop=="diag" then
            T(tr("线路延迟对照","Compare latency"),92,89,12)
            T("/latency steam",92,111,10);T("/latency udp IP:PORT",92,125,10);T("/latency status",92,139,10)
            button("dismiss",tr("返回","Back"),286,160,75,17,function()s.pop=nil end,true,false,"main")
        else
            s.address=typed or s.address
            T(s.pop=="add" and tr("添加服务器","Add server") or tr("通过IP加入","Join by IP"),91,86,12)
            T(tr("地址与端口","Address and port"),92,106,10,C.dim)
            T((s.address or "").."_",92,122,12,C.ink,266);box(origin,91,139,270,1,rule)
            local function accept()
                local addr=s.address or "";local host,port=endpoint.parse(addr)
                if not host then s.note=tr("请输入 地址:端口","Enter HOST:PORT");return end
                if s.pop=="add" then
                    local found=false;for _,r in ipairs(s.servers) do if r.id==addr then found=true end end
                    if not found then s.servers[#s.servers+1]={id=addr,src="ip",name=addr} end
                    local lines={};for _,r in ipairs(s.servers) do lines[#lines+1]=r.name.."\t"..r.id.."\t"..(r.mode or "") end
                    assert(cfg.online_file("servers",table.concat(lines,"\n")),"Cannot save server list")
                    N.menu_text_end();s.pop=nil;s.edit=nil;s.note=nil
                else
                    N.menu_text_end();s.edit=nil;s.pop=nil;join({id=addr,src="ip"})
                end
            end
            button("accept",s.pop=="add" and tr("保存","Save") or tr("加入","Join"),285,155,77,17,accept,true,false,"main")
            button("cancel",tr("取消","Cancel"),195,155,75,17,function()N.menu_text_end();s.edit=nil;s.pop=nil end)
        end
    end
    if s.note then T(s.note,18,237,10,C.red,338) end
    T(tr("方向键 移动     确认 选择     Q / E 换页     Esc 返回","Arrows: move     Enter: select     Q/E: tabs     Esc: back"),12,253,10,C.muted,387)
    local current,pressed
    for _,b in ipairs(controls) do if b.id==s.focus then current=b end
        if (moved or clicked) and hit(b.x,b.y,b.w,b.h) then s.focus=b.id;current=b;if clicked then pressed=b end end
    end
    if not current then current=controls[1];if current then s.focus=current.id end end
    if pressed then pressed.act(true)
    elseif key==13 or key==32 then if current then current.act(false) end
    elseif not modal and (key==69 or key==9) then turn(s.tab+1)
    elseif not modal and key==81 then turn(s.tab-1)
    elseif current and (key==37 or key==38 or key==39 or key==40) then
        local dx=key==37 and -1 or key==39 and 1 or 0
        local dy=key==38 and -1 or key==40 and 1 or 0
        local best,cost
        for _,b in ipairs(controls) do
            local x=(b.x+b.w/2)-(current.x+current.w/2);local y=(b.y+b.h/2)-(current.y+current.h/2)
            local along=x*dx+y*dy;local cross=math.abs(dx*y-dy*x)
            local weight=along+cross*4
            if along>1 and (not cost or weight<cost) then best,cost=b,weight end
        end
        if best then s.focus=best.id end
    end
    return keep
end
return M
