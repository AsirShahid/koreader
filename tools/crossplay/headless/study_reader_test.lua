-- Private shelf behavior, using only synthetic examples. Never sync or log article content.
local U = require("ui/uimanager")
local Screen = require("device").screen
local Reader = require("apps/reader/readerui")
local Store = require("amboss_store")
local BS = require("amboss_bookshelf")
local root = os.getenv("KO_HOME") .. "/books"
local cp = G_reader_settings:readSetting("crossplay") or {}
cp.books_dir = root
G_reader_settings:saveSetting("crossplay", cp)
local failures, checks = 0, 0
local function check(k,ok)
    checks = checks + 1
    io.stderr:write("CHECK " .. k .. (ok and " PASS" or " FAIL") .. "\n")
    if not ok then failures = failures + 1 end
end
local function shot(k)
    U:setDirty("all", "full"); U:forceRePaint()
    Screen:shot(os.getenv("KO_SHOTS") .. "/" .. k .. ".png")
end
local r = "AMBOSS/Radiology/Primer/01-RADP01--r1.epub"
local t = "AMBOSS/Radiology/Ultrasound/01-RADU01--r2.epub"
local plan = { articles = {
    RADP01 = {course="Radiology",block="Primer",title="01 Light and shadow",relpath=r,book_id="amboss-RADP01-r1",delivered=true},
    RADU01 = {course="Radiology",block="Ultrasound",title="01 Waves and echoes",relpath=t,book_id="amboss-RADU01-r2",delivered=true},
    A1 = {course="Class",block="Block",title="Study example",relpath="AMBOSS/Class/a.epub",book_id="amboss-A1-r1",delivered=true},
}, study = { previews={RADP01="Review the reference image before continuing.",A1="The second example is in a different collection."},
    context={A2="Example in this library"}, external={["https://example.org/source"]={"Citation","A source note.","Example"}},
    links={["https://radiology.asir.dev/#l01"]="RADP01"}, terms={shadow="A region behind the reflector."} } }
local fp=assert(io.open(os.getenv("KO_HOME").."/books/xkcd/img/3334.png","rb"))
local png=require("mime").b64(fp:read("*a"));fp:close()
plan.study.covers={[plan.articles.RADU01.book_id]=png,[plan.articles.A1.book_id]=png}
Store.savePlan(plan)
local function test()
    for i=#U._window_stack,1,-1 do
        local w=U._window_stack[i].widget
        if getmetatable(w)==require("ui/widget/infomessage") then U:close(w) end
    end
    local shelf=U._window_stack[#U._window_stack].widget
    check("Bookshelf loaded",shelf.name=="bookshelf")
    if shelf.name=="bookshelf" then
        shelf:_selectChip("rads"); shelf:_rebuild(); shot("shelf")
        check("Rads chip selected",shelf.chip=="rads")
    end
    local items = BS.Spec.fetch(nil,{kind="all"})
    check("AMBOSS excludes radiology", #items==1 and items[1].eid=="A1")
    check("separate source", BS.Rads~=nil)
    local us=BS.Rads.fetch(nil,{kind="Ultrasound"})
    check("cover thumbnails on both shelves",us[1].cover_image_path and items[1].cover_image_path)
    if BS.Rads then
        local folders = BS.Rads.fetch(nil,nil)
        local primer = BS.Rads.fetch(nil,{kind="Primer"})
        check("two sections", #folders==2 and folders[1].title=="Primer" and folders[2].title=="Ultrasound")
        check("one primer, no double count", #primer==1 and primer[1].author=="Radiology" and primer[1].local_path==root.."/"..r)
    end
    local path=root.."/"..t
    local ds=require("docsettings"):open(path)
    ds:saveSetting("percent_finished",0.99);ds:saveSetting("summary",{status="reading"});ds:flush()
    Store.queueClosedBook(path)
    check("99 percent alone is not Finished",Store.loadReturnQueue().books[plan.articles.RADU01.book_id].status=="reading")
    ds:saveSetting("summary",{status="complete"});ds:flush();Store.queueClosedBook(path)
    check("Finished queued for exact edition",Store.loadReturnQueue().books[plan.articles.RADU01.book_id].status=="finished")
    local function findItem(text)
        for _, k in ipairs({"_page_items","_items","items"}) do
            for _, v in ipairs(shelf[k] or {}) do
                if type(v)=="table" and tostring(v.label or v.display_title or v.title):find(text,1,true) then return v end
            end
        end
    end
    local entry=findItem("Ultrasound")
    check("Ultrasound selectable",entry~=nil)
    if entry then shelf:_expandOpdsNav(entry) end
    U:scheduleIn(2, function()
        shot("ultrasound")
        check("Ultrasound drill-down",findItem("Waves and echoes")~=nil)
        Reader:showReader(root.."/"..r)
    end)
    U:scheduleIn(4, function()
        local ui=Reader.instance
        for i=#U._window_stack,1,-1 do
            local w=U._window_stack[i].widget
            if getmetatable(w)==require("ui/widget/infomessage") then U:close(w) end
        end
        shot("front")
        local pos=ui.document:getXPointer()
        local function preview(url,name)
            ui.link:onGotoLink({xpointer=url},false,true)
            local w=U._window_stack[#U._window_stack].widget
            U:forceRePaint()
            check(name.." bottom sheet",w.name=="study_preview" and math.abs(w.frame.dimen.y-Screen:getHeight()/2)<20)
            if w.name=="study_preview" then shot(name);w:onClose() elseif w~=ui then U:close(w) end
            check(name.." kept place", Reader.instance==ui and ui.document:getXPointer()==pos)
        end
        preview("https://radiology.asir.dev/#l01","rads")
        preview("amboss://article/A1?title=Example","study")
        preview("https://example.org/source","reference")
        preview("amboss://article/A2?title=Missing","context")
        local defs=ui.dictionary:startSdcv("shadow", nil, false)
        check("radiology definition first",defs and defs[1] and defs[1].dict=="Radiology")
        local d=ui.dictionary
        d:stardictLookup("shadow",{},false)
        local win=d.dict_window
        check("native popup without StarDict",win and win.results[1].dict=="Radiology")
        if win then shot("dictionary");win:onClose() end
        ui.link:onGoToExternalLink("amboss://article/A1?title=Example")
        local sheet=U._window_stack[#U._window_stack].widget
        check("open action",sheet.buttons_table[1][2].text=="Open article")
        sheet.buttons_table[1][2].callback()
        U:scheduleIn(3, function()
            check("explicit open",Reader.instance.document.file==root.."/AMBOSS/Class/a.epub")
            shot("class")
            io.stderr:write("STUDY "..(failures==0 and "PASS" or "FAIL").." "..checks.." checks\n")
            U:quit()
        end)
    end)
end
U:scheduleIn(5,test)
