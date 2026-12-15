#include <Geode/ui/ColorPickPopup.hpp>
#include <algorithm>
#include <Geode/Geode.hpp>
#include <Geode/modify/EditorUI.hpp>
#include <Geode/ui/Popup.hpp>
#include <Geode/binding/LevelEditorLayer.hpp>
#include <Geode/binding/UndoObject.hpp>
#include <fmt/format.h>
#include <cmath>
#include <set>
#include <tuple>
#include <vector>
#include <string>
#include <utility>

using namespace geode::prelude;
namespace {
using Cell = std::pair<int,int>;
constexpr Cell steps[] = {{1,0},{0,1},{-1,0},{0,-1}};
struct Theme { char const* name; char const* detail; ccColor3B core, rim; };
const Theme themes[] = {
    {"Neon Cyber", "Diamond nodes and twin rails", {18,22,46},{0,235,255}},
    {"Glow Minimal", "Thin lines and soft corners", {26,30,52},{130,170,255}},
    {"Retro Grid", "Alternating pixel tiles", {42,16,64},{255,70,195}},
    {"Circuit Crimson", "Angled traces and signal bars", {32,10,16},{255,45,65}}
};
const ccColor3B presets[]={{18,24,48},{0,235,255},{255,50,90},{175,70,255},{65,245,145},{255,200,60}};

// Offset white's saturation and value locally rather than editing shared channels.
std::string tint(ccColor3B c) {
    double r=c.r, g=c.g, b=c.b;
    double v=std::max({r,g,b}), d=v-std::min({r,g,b}), hue=0;
    if (d>0) hue=60*(v==r ? (g-b)/d : v==g ? 2+(b-r)/d : 4+(r-g)/d);
    if (hue>180) hue-=360;
    return fmt::format("{}a{:.5f}a{:.5f}a1a1",int(std::round(hue)),v ? d/v : 0,v/255.-1);
}

std::string decorate(int style, ccColor3B core, ccColor3B rim, bool pillars, int requested) {
    const auto primary=tint(rim), secondary=tint(core);
    auto level = LevelEditorLayer::get();
    if (!level || !level->m_objects) return "Editor unavailable.";
    std::set<Cell> cells;
    std::set<std::tuple<int,int,int>> occupied;
    std::set<int> layers;
    for (auto obj : CCArrayExt<GameObject*>(level->m_objects)) {
        layers.insert(obj->m_editorLayer);
        layers.insert(obj->m_editorLayer2);
        auto p = obj->getPosition();
        if (!std::isfinite(p.x) || !std::isfinite(p.y) ||
            std::abs(p.x)>10000000 || std::abs(p.y)>10000000) continue;
        int x = static_cast<int>(std::round(p.x));
        int y = static_cast<int>(std::round(p.y));
        if (std::abs(p.x-x)>.01f || std::abs(p.y-y)>.01f) continue;
        occupied.emplace(obj->m_objectID,x,y);
        // Restrict the footprint to known full squares, not slopes or half blocks.
        if (obj->m_objectID != 1 || obj->m_objectType != GameObjectType::Solid ||
            obj->m_isPassable || obj->m_isNoTouch || (x-15)%30 || (y-15)%30 ||
            std::abs(obj->m_customScaleX-1.f)>.001f ||
            std::abs(obj->m_customScaleY-1.f)>.001f ||
            std::abs(std::remainder(obj->getRotation(),90.f))>.01f) continue;
        cells.emplace((x-15)/30,(y-15)/30);
    }
    if (cells.empty()) return "No standard grid blocks (ID 1).";
    if (requested && layers.contains(requested)) return "Layer in use. Choose Auto or an empty layer.";
    int layer = requested ? requested : 1;
    while (layer<=999 && layers.contains(layer)) ++layer;
    if (layer>999) return "No empty layer in 1-999.";
    std::string data;
    int count = 0;
    auto emit = [&](int id,int x,int y,double w,double h,std::string const& color,int angle,int z) {
        if (count>10000 || !occupied.emplace(id,x,y).second) return;
        ++count;
        data += fmt::format("1,{},2,{},3,{},6,{},20,{},21,1011,41,1,43,{},24,{},25,{},128,{:.3f},129,{:.3f};",
                            id,x,y,angle,layer,color,z<0 ? -5 : 5,z,w,h);
    };
    auto remaining = cells;
    while (!remaining.empty()) {
        std::vector<Cell> group{*remaining.begin()};
        remaining.erase(group.front());
        int left = group.front().first;
        for (size_t i=0;i<group.size();++i) {
            auto [x,y] = group[i];
            for (auto [dx,dy] : steps) {
                Cell next{x+dx,y+dy};
                if (remaining.erase(next)) group.push_back(next);
            }
        }
        if (pillars) {
            int right=left;
            for (auto c : group) right=std::max(right,c.first);
            std::set<int> cols{left};
            if (right-left>=2) cols.insert(right);
            if (right-left>=5) cols.insert(left+(right-left)/2);
            for (int col : cols) {
                int low=1000000;
                for (auto c : group) if (c.first==col) low=std::min(low,c.second);
                for (int row=low-1;row>=0 && row>=low-48;--row) {
                    if (cells.contains({col,row})) break;
                    int x=col*30+15,y=row*30+15;
                    emit(211,x,y,.58,1,secondary,0,-6);
                    for (int side : {-8,8}) emit(211,x+side,y,.05,.96,primary,0,-5);
                    if (count>10000) return "Over 10,000 pieces. Nothing added.";
                }
            }
        }
        for (auto [a,b] : group) {
            int x=30*a+15, y=30*b+15;
            bool edge[4]{};
            for (int i=0;i<4;++i) {
                auto [dx,dy]=steps[i];
                edge[i]=!cells.contains({a+dx,b+dy});
                if (edge[i]) {
                    double thin = style==1 ? .05 : .09;
                    emit(211,x+dx*13,y+dy*13,dx?thin:.90,dy?thin:.90,primary,0,3);
                }
            }
            emit(211,x,y-1,.94,.90,secondary,0,0);
            if (edge[1] && style!=1) emit(211,x,y+10,.72,.04,primary,0,2);
            if (style==3) {
                emit(211,x-6,y-3,.26,.07,primary,0,2);
                emit(211,x,y,.29,.07,primary,-45,2);
                emit(211,x+6,y+3,.26,.07,primary,0,2);
            } else if (style==0) {
                emit(211,x,y,.26,.26,primary,45,2);
                if (edge[3] && (a-left)%3==0) emit(211,x,y-7,.11,.18,primary,0,2);
            } else if (style==2) {
                for (int dx : {-6,6}) for (int dy : {-6,6})
                    emit(211,x+dx,y+dy,.32,.32,dx==dy?primary:secondary,0,2);
            }
            if (style!=2) for (int i=0;i<4;++i) {
                int j=(i+1)%4;
                if (edge[i] && edge[j]) {
                    int cx=x+11*(steps[i].first+steps[j].first);
                    int cy=y+11*(steps[i].second+steps[j].second);
                    emit(504,cx,cy,.24,.24,primary,0,1);
                }
            }
            if (count>10000) return "Over 10,000 pieces. Nothing added.";
        }
    }
    if (!count) return "No new pieces needed.";
    // Suppress automatic undo; register only the actual returned objects.
    auto made=level->createObjectsFromString(data,true,false);
    if (!made || !made->count()) return "No pieces created. Check level limit.";
    for (auto obj : CCArrayExt<GameObject*>(made)) obj->m_isNoTouch=true;
    level->addToUndoList(UndoObject::createWithArray(made,UndoCommand::Paste),false);
    level->updateObjectColors(made);
    return fmt::format("Added {}/{} on layer {}. Undo once to revert.",made->count(),count,layer);
}

class BloomPopup final : public geode::Popup {
    int style=0, layer=0;
    bool pillars=true;
    ccColor3B colors[2]{};
    CCLabelBMFont *titleText=nullptr,*description=nullptr,*options=nullptr,*status=nullptr;
    CCSprite* samples[2]{};
    CCLabelBMFont* text(char const* value,float x,float y,float size) {
        auto label=CCLabelBMFont::create(value,"bigFont.fnt");
        label->setScale(size);
        label->setPosition({x,y});
        m_mainLayer->addChild(label);
        return label;
    }
    void item(CCNode* face,int tag,float x,float y) {
        auto button=CCMenuItemSpriteExtra::create(face,this,menu_selector(BloomPopup::press));
        button->setTag(tag);
        button->setPosition({x,y});
        m_buttonMenu->addChild(button);
    }
    void button(char const* caption,int tag,float x,float y,float scale=.55f) {
        auto face=ButtonSprite::create(caption);
        face->setScale(scale);
        item(face,tag,x,y);
    }
    void arrow(int tag,float x,float y,bool right) {
        auto face=CCSprite::createWithSpriteFrameName("GJ_arrow_01_001.png");
        face->setFlipX(right);
        face->setScale(.55f);
        item(face,tag,x,y);
    }
    void refresh(bool reset=false) {
        auto const& t=themes[style];
        if (reset) { colors[0]=t.core; colors[1]=t.rim; }
        titleText->setString(fmt::format("{}  {}/4",t.name,style+1).c_str());
        description->setString(t.detail);
        for (int i=0;i<2;++i) samples[i]->setColor(colors[i]);
        options->setString(fmt::format("{}   /   {}",pillars?"On":"Off",layer?std::to_string(layer):"Auto").c_str());
        status->setString("Tap RGB for custom colors");
    }
    void press(CCObject* sender) {
        int id=static_cast<CCNode*>(sender)->getTag();
        if (id==0 || id==1) { style=(style+(id?1:3))%4; refresh(true); return; }
        if (id==2) pillars=!pillars;
        if (id==3) layer=(layer+1)%11;
        if (id==4) {
            auto msg=decorate(style,colors[0],colors[1],pillars,layer);
            status->setString(msg.c_str());
            status->setScale(std::min(.38f,380.f/status->getContentSize().width));
            return;
        }
        if (id==5 || id==6) {
            int row=id-5;
            if (auto picker=ColorPickPopup::create(colors[row])) {
                picker->setCallback([owner=Ref<BloomPopup>(this),row](ccColor4B const& c) {
                    owner->colors[row]=ccColor3B{c.r,c.g,c.b};
                    owner->refresh();
                });
                picker->show();
            }
            return;
        }
        if (id>=10 && id<22) colors[(id-10)/6]=presets[(id-10)%6];
        refresh();
    }
    bool panel() {
        if (!Popup::init(420.f,285.f)) return false;
        setTitle("EdgeBloom Auto Deco");
        titleText=text("Style",210,231,.60f);
        description=text("Pattern",210,208,.34f);
        arrow(0,42,222,false); arrow(1,378,222,true);
        for (int row=0;row<2;++row) {
            float y=174.f-35.f*row;
            text(row?"Secondary":"Primary",68,y,.36f);
            for (int k=-1;k<6;++k) {
                auto chip=CCSprite::create("square02_001.png");
                if (!chip) return false;
                chip->setScale((k<0?27.f:22.f)/chip->getContentSize().width);
                if (k<0) samples[row]=chip;
                else chip->setColor(presets[k]);
                item(chip,k<0?5+row:10+row*6+k,k<0?132.f:169.f+29.f*k,y);
            }
            button("RGB",5+row,366,y);
        }
        button("Pillars",2,84,98);
        options=text("On / Auto",210,98,.42f);
        button("Layer",3,336,98);
        button("Decorate Level",4,210,56,.80f);
        status=text("Status",210,21,.36f);
        refresh(true);
        return true;
    }
public:
    static BloomPopup* create() {
        auto p=new BloomPopup();
        if (!p->panel()) { delete p; return nullptr; }
        p->autorelease();
        return p;
    }
};
}
class $modify(BloomEditor, EditorUI) {
    bool init(LevelEditorLayer* level) {
        if (!EditorUI::init(level)) return false;
        auto menu=CCMenu::create();
        menu->setID("edgebloom-menu");
        auto size=CCDirector::sharedDirector()->getWinSize();
        menu->setPosition({size.width*.5f,size.height-48.f});
        auto spr=ButtonSprite::create("Deco");
        spr->setScale(.55f);
        auto item=CCMenuItemSpriteExtra::create(spr,this,menu_selector(BloomEditor::openBloom));
        menu->addChild(item);
        addChild(menu,100);
        return true;
    }
    void openBloom(CCObject*) {
        if (auto panel=BloomPopup::create()) panel->show();
    }
};
