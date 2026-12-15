#include <Geode/Geode.hpp>
#include <Geode/modify/EditorUI.hpp>
#include <Geode/ui/Popup.hpp>
#include <Geode/ui/SliderNode.hpp>
#include <Geode/utils/cocos.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <functional>
#include <queue>
#include <sstream>
#include <string>
#include <unordered_set>
#include <utility>
#include <vector>

using namespace geode::prelude;

namespace {
    // Dedicated color channels reserved for Auto Deco output so base level channels (1-4) stay intact.
    constexpr int kPrimaryColorChannel = 50;
    constexpr int kSecondaryColorChannel = 51;
    constexpr int kGlowColorChannel = 52;

    constexpr float kGridSize = 30.0f;
    constexpr float kGridHalf = 15.0f;

    struct DecoStyle {
        char const* name;
        char const* subtitle;
        ccColor3B defaultPrimary;
        ccColor3B defaultSecondary;
        int innerFillObjectID;
        int innerDetailObjectID;
        int edgeLineObjectID;
        int cornerAccentObjectID;
        int pillarObjectID;
        float innerDetailScale;
        float cornerScale;
        bool doubleBorder;
        bool blendGlow;
    };

    constexpr std::array<DecoStyle, 4> kStyles = {{
        {
            "Neon Cyber",
            "Dark core, glowing neon edges & circuit nodes",
            ccColor3B{18, 22, 46},
            ccColor3B{0, 235, 255},
            211,  // Colorable square fill
            468,  // Tech / circuit interior overlay
            507,  // 3D outline / border strip
            494,  // Neon accent bar / node
            211,  // Pillar body
            0.78f,
            0.70f,
            true,
            true
        },
        {
            "Glow Minimal",
            "Clean gradient fill with soft rim highlights",
            ccColor3B{26, 30, 52},
            ccColor3B{130, 170, 255},
            211,
            1764, // Smooth circular glow center
            507,
            509,  // Clean corner cap
            211,
            0.55f,
            0.90f,
            false,
            true
        },
        {
            "Retro Grid",
            "Synthwave grid blocks & crisp pixel framing",
            ccColor3B{42, 16, 64},
            ccColor3B{255, 70, 195},
            211,
            467,  // Classic grid detail overlay
            507,
            508,
            211,
            0.90f,
            0.85f,
            true,
            true
        },
        {
            "Circuit Crimson",
            "Obsidian interiors with razor-sharp pulse rims",
            ccColor3B{32, 10, 16},
            ccColor3B{255, 45, 65},
            211,
            470,  // Sharp geometric interior detail
            507,
            494,
            211,
            0.82f,
            0.75f,
            true,
            true
        }
    }};

    constexpr std::array<ccColor3B, 6> kPresetColors = {{
        ccColor3B{18, 24, 48},   // Deep Midnight
        ccColor3B{0, 235, 255},  // Neon Cyan
        ccColor3B{255, 50, 90},  // Crimson Pulse
        ccColor3B{175, 70, 255}, // Electric Violet
        ccColor3B{65, 245, 145}, // Cyber Mint
        ccColor3B{255, 200, 60}  // Solar Gold
    }};

    struct GridCoord {
        int col = 0;
        int row = 0;

        bool operator==(GridCoord const& other) const {
            return col == other.col && row == other.row;
        }
    };

    struct GridCoordHash {
        std::size_t operator()(GridCoord const& c) const noexcept {
            auto h1 = std::hash<int>{}(c.col);
            auto h2 = std::hash<int>{}(c.row);
            return h1 ^ (h2 * 0x9e3779b9U + (h1 << 6) + (h1 >> 2));
        }
    };

    struct BlockCluster {
        std::vector<GridCoord> cells;
        int minCol = 0;
        int maxCol = 0;
        int minRow = 0;
        int maxRow = 0;
    };

    struct PlacedKey {
        int objectID = 0;
        int qx = 0;
        int qy = 0;

        bool operator==(PlacedKey const& other) const {
            return objectID == other.objectID && qx == other.qx && qy == other.qy;
        }
    };

    struct PlacedKeyHash {
        std::size_t operator()(PlacedKey const& k) const noexcept {
            std::size_t h = std::hash<int>{}(k.objectID);
            h ^= std::hash<int>{}(k.qx) + 0x9e3779b9U + (h << 6) + (h >> 2);
            h ^= std::hash<int>{}(k.qy) + 0x9e3779b9U + (h << 6) + (h >> 2);
            return h;
        }
    };

    int quantizeCoord(float v) {
        return static_cast<int>(std::lround(v * 2.0f));
    }

    GridCoord worldToGrid(CCPoint const& pos) {
        int col = static_cast<int>(std::lround((pos.x - kGridHalf) / kGridSize));
        int row = static_cast<int>(std::lround((pos.y - kGridHalf) / kGridSize));
        return {col, row};
    }

    CCPoint gridToWorld(GridCoord const& coord) {
        return {
            static_cast<float>(coord.col) * kGridSize + kGridHalf,
            static_cast<float>(coord.row) * kGridSize + kGridHalf
        };
    }

    bool isSolidGridBlock(GameObject* obj, int targetLayer) {
        if (!obj) return false;
        if (obj->m_editorLayer == targetLayer) return false;
        if (obj->m_isNoTouch) return false;
        if (obj->m_objectType != GameObjectType::Solid) return false;

        auto size = obj->getContentSize();
        float w = std::fabs(size.width * obj->getScaleX());
        float h = std::fabs(size.height * obj->getScaleY());

        // Filter to standard 30x30 grid blocks (excluding giant/micro scaled blocks or thin slabs).
        return (w >= 20.0f && w <= 40.0f && h >= 20.0f && h <= 40.0f);
    }

    int findNextFreeEditorLayer(LevelEditorLayer* editorLayer) {
        std::unordered_set<int> usedLayers;
        if (editorLayer && editorLayer->m_objects) {
            for (auto* obj : CCArrayExt<GameObject*>(editorLayer->m_objects)) {
                if (obj) {
                    usedLayers.insert(obj->m_editorLayer);
                }
            }
        }
        for (int layer = 1; layer <= 20; ++layer) {
            if (!usedLayers.contains(layer)) {
                return layer;
            }
        }
        return 1;
    }

    void applyColorChannel(
        GJEffectManager* em,
        int channelID,
        ccColor3B const& color,
        float opacity,
        bool blending
    ) {
        if (!em) return;
        if (auto* action = em->getColorAction(channelID)) {
            action->m_fromColor = color;
            action->m_toColor = color;
            action->m_color = color;
            action->m_fromOpacity = opacity;
            action->m_toOpacity = opacity;
            action->m_blending = blending;
            action->m_duration = 0.0f;
            action->m_colorID = channelID;
        }
    }

    ccColor3B brightenColor(ccColor3B const& c, float boost) {
        auto clampByte = [](float v) -> uint8_t {
            return static_cast<uint8_t>(std::clamp(std::lround(v), 0L, 255L));
        };
        return {
            clampByte(static_cast<float>(c.r) + (255.0f - static_cast<float>(c.r)) * boost),
            clampByte(static_cast<float>(c.g) + (255.0f - static_cast<float>(c.g)) * boost),
            clampByte(static_cast<float>(c.b) + (255.0f - static_cast<float>(c.b)) * boost)
        };
    }

    class ObjectStringBuilder {
    public:
        explicit ObjectStringBuilder(
            std::unordered_set<PlacedKey, PlacedKeyHash>& existingObjects,
            int targetLayer
        ) : m_existing(existingObjects), m_targetLayer(targetLayer) {}

        bool appendObject(
            int objectID,
            float x,
            float y,
            float rotation,
            int primaryColorID,
            int secondaryColorID,
            int zLayer,
            int zOrder,
            float scale = 1.0f,
            bool flipX = false,
            bool flipY = false
        ) {
            PlacedKey key{objectID, quantizeCoord(x), quantizeCoord(y)};
            if (m_existing.contains(key)) {
                return false;
            }
            m_existing.insert(key);

            if (m_count > 0) {
                m_stream << ';';
            }

            m_stream << "1," << objectID
                     << ",2," << x
                     << ",3," << y;

            if (flipX) {
                m_stream << ",4,1";
            }
            if (flipY) {
                m_stream << ",5,1";
            }
            if (std::fabs(rotation) > 0.01f) {
                m_stream << ",6," << rotation;
            }

            m_stream << ",20," << m_targetLayer
                     << ",21," << primaryColorID
                     << ",22," << secondaryColorID
                     << ",24," << zLayer
                     << ",25," << zOrder;

            if (std::fabs(scale - 1.0f) > 0.001f) {
                m_stream << ",32," << scale;
            }

            // Key 121 = No Touch in GD 2.2+ object strings.
            m_stream << ",121,1";

            ++m_count;
            return true;
        }

        std::string str() const {
            return m_stream.str();
        }

        int count() const {
            return m_count;
        }

    private:
        std::unordered_set<PlacedKey, PlacedKeyHash>& m_existing;
        int m_targetLayer = 1;
        int m_count = 0;
        std::ostringstream m_stream;
    };

    std::vector<BlockCluster> groupContiguousBlocks(std::unordered_set<GridCoord, GridCoordHash> const& occupied) {
        std::unordered_set<GridCoord, GridCoordHash> visited;
        visited.reserve(occupied.size());
        std::vector<BlockCluster> clusters;

        constexpr std::array<GridCoord, 4> dirs = {{
            {1, 0}, {-1, 0}, {0, 1}, {0, -1}
        }};

        for (auto const& start : occupied) {
            if (visited.contains(start)) continue;

            BlockCluster cluster;
            cluster.minCol = start.col;
            cluster.maxCol = start.col;
            cluster.minRow = start.row;
            cluster.maxRow = start.row;

            std::queue<GridCoord> q;
            q.push(start);
            visited.insert(start);

            while (!q.empty()) {
                GridCoord cur = q.front();
                q.pop();

                cluster.cells.push_back(cur);
                cluster.minCol = std::min(cluster.minCol, cur.col);
                cluster.maxCol = std::max(cluster.maxCol, cur.col);
                cluster.minRow = std::min(cluster.minRow, cur.row);
                cluster.maxRow = std::max(cluster.maxRow, cur.row);

                for (auto const& d : dirs) {
                    GridCoord next{cur.col + d.col, cur.row + d.row};
                    if (occupied.contains(next) && !visited.contains(next)) {
                        visited.insert(next);
                        q.push(next);
                    }
                }
            }

            clusters.push_back(std::move(cluster));
        }

        return clusters;
    }

    struct DecorationResult {
        int clustersFound = 0;
        int objectsCreated = 0;
        int targetLayer = 1;
    };

    DecorationResult runAutoDecoration(
        LevelEditorLayer* editorLayer,
        EditorUI* editorUI,
        DecoStyle const& style,
        ccColor3B primaryColor,
        ccColor3B secondaryColor,
        bool addPillars,
        int requestedLayer // 0 = Auto (next free), >= 1 = explicit layer
    ) {
        DecorationResult result{};
        if (!editorLayer || !editorLayer->m_objects) {
            return result;
        }

        int targetLayer = (requestedLayer <= 0)
            ? findNextFreeEditorLayer(editorLayer)
            : requestedLayer;
        result.targetLayer = targetLayer;

        std::unordered_set<GridCoord, GridCoordHash> occupied;
        std::unordered_set<PlacedKey, PlacedKeyHash> existingObjects;

        for (auto* obj : CCArrayExt<GameObject*>(editorLayer->m_objects)) {
            if (!obj) continue;
            auto pos = obj->getPosition();
            existingObjects.insert({obj->m_objectID, quantizeCoord(pos.x), quantizeCoord(pos.y)});

            if (isSolidGridBlock(obj, targetLayer)) {
                occupied.insert(worldToGrid(pos));
            }
        }

        if (occupied.empty()) {
            return result;
        }

        auto clusters = groupContiguousBlocks(occupied);
        result.clustersFound = static_cast<int>(clusters.size());

        // Configure dedicated Auto-Deco color channels prior to instantiating objects.
        if (auto* em = editorLayer->m_effectManager) {
            applyColorChannel(em, kPrimaryColorChannel, primaryColor, 1.0f, false);
            applyColorChannel(em, kSecondaryColorChannel, secondaryColor, 1.0f, false);
            applyColorChannel(em, kGlowColorChannel, brightenColor(secondaryColor, 0.35f), 0.78f, style.blendGlow);
        }

        ObjectStringBuilder builder(existingObjects, targetLayer);

        for (auto const& cluster : clusters) {
            for (auto const& cell : cluster.cells) {
                CCPoint center = gridToWorld(cell);

                bool hasTop = occupied.contains({cell.col, cell.row + 1});
                bool hasBottom = occupied.contains({cell.col, cell.row - 1});
                bool hasLeft = occupied.contains({cell.col - 1, cell.row});
                bool hasRight = occupied.contains({cell.col + 1, cell.row});

                // 1. Interior fill block (non-touch visual core).
                builder.appendObject(
                    style.innerFillObjectID,
                    center.x,
                    center.y,
                    0.0f,
                    kPrimaryColorChannel,
                    kSecondaryColorChannel,
                    -3,
                    -2,
                    0.96f
                );

                // 2. Interior pattern / tech detail overlay.
                bool isCheckerNode = ((cell.col + cell.row) & 1) == 0;
                if (isCheckerNode || style.innerDetailObjectID != 1764) {
                    builder.appendObject(
                        style.innerDetailObjectID,
                        center.x,
                        center.y,
                        0.0f,
                        kSecondaryColorChannel,
                        kPrimaryColorChannel,
                        -3,
                        -1,
                        style.innerDetailScale
                    );
                }

                // 3. Exposed edge borders aligned cleanly to outer perimeter.
                if (!hasTop) {
                    builder.appendObject(
                        style.edgeLineObjectID,
                        center.x,
                        center.y + 13.5f,
                        0.0f,
                        kSecondaryColorChannel,
                        kGlowColorChannel,
                        -1,
                        2,
                        1.0f
                    );
                    if (style.doubleBorder) {
                        builder.appendObject(
                            style.edgeLineObjectID,
                            center.x,
                            center.y + 10.5f,
                            0.0f,
                            kGlowColorChannel,
                            kSecondaryColorChannel,
                            -1,
                            1,
                            0.85f
                        );
                    }
                }
                if (!hasBottom) {
                    builder.appendObject(
                        style.edgeLineObjectID,
                        center.x,
                        center.y - 13.5f,
                        180.0f,
                        kSecondaryColorChannel,
                        kGlowColorChannel,
                        -1,
                        2,
                        1.0f
                    );
                }
                if (!hasLeft) {
                    builder.appendObject(
                        style.edgeLineObjectID,
                        center.x - 13.5f,
                        center.y,
                        270.0f,
                        kSecondaryColorChannel,
                        kGlowColorChannel,
                        -1,
                        2,
                        1.0f
                    );
                }
                if (!hasRight) {
                    builder.appendObject(
                        style.edgeLineObjectID,
                        center.x + 13.5f,
                        center.y,
                        90.0f,
                        kSecondaryColorChannel,
                        kGlowColorChannel,
                        -1,
                        2,
                        1.0f
                    );
                }

                // 4. Outer corner glow / accent pieces.
                if (!hasTop && !hasLeft) {
                    builder.appendObject(
                        style.cornerAccentObjectID,
                        center.x - 11.0f,
                        center.y + 11.0f,
                        0.0f,
                        kGlowColorChannel,
                        kSecondaryColorChannel,
                        -1,
                        4,
                        style.cornerScale
                    );
                }
                if (!hasTop && !hasRight) {
                    builder.appendObject(
                        style.cornerAccentObjectID,
                        center.x + 11.0f,
                        center.y + 11.0f,
                        90.0f,
                        kGlowColorChannel,
                        kSecondaryColorChannel,
                        -1,
                        4,
                        style.cornerScale
                    );
                }
                if (!hasBottom && !hasLeft) {
                    builder.appendObject(
                        style.cornerAccentObjectID,
                        center.x - 11.0f,
                        center.y - 11.0f,
                        270.0f,
                        kGlowColorChannel,
                        kSecondaryColorChannel,
                        -1,
                        4,
                        style.cornerScale
                    );
                }
                if (!hasBottom && !hasRight) {
                    builder.appendObject(
                        style.cornerAccentObjectID,
                        center.x + 11.0f,
                        center.y - 11.0f,
                        180.0f,
                        kGlowColorChannel,
                        kSecondaryColorChannel,
                        -1,
                        4,
                        style.cornerScale
                    );
                }
            }

            // 5. Optional background support pillars dropped beneath floating cluster edges.
            if (addPillars && cluster.minRow > 1) {
                int span = cluster.maxCol - cluster.minCol + 1;
                std::vector<int> pillarCols;
                pillarCols.push_back(cluster.minCol);
                if (span >= 3) {
                    pillarCols.push_back(cluster.maxCol);
                }
                if (span >= 6) {
                    pillarCols.push_back((cluster.minCol + cluster.maxCol) / 2);
                }

                for (int pCol : pillarCols) {
                    // Find the lowest solid row in this column inside the cluster.
                    int lowestRow = cluster.maxRow;
                    bool foundInCol = false;
                    for (auto const& c : cluster.cells) {
                        if (c.col == pCol) {
                            lowestRow = std::min(lowestRow, c.row);
                            foundInCol = true;
                        }
                    }
                    if (!foundInCol || lowestRow <= 0) continue;

                    for (int r = lowestRow - 1; r >= 0; --r) {
                        // Stop if the pillar reaches another solid structure.
                        if (occupied.contains({pCol, r})) break;

                        CCPoint pCenter = gridToWorld({pCol, r});
                        builder.appendObject(
                            style.pillarObjectID,
                            pCenter.x,
                            pCenter.y,
                            0.0f,
                            kPrimaryColorChannel,
                            kSecondaryColorChannel,
                            -5,
                            -6,
                            0.92f
                        );
                        builder.appendObject(
                            style.edgeLineObjectID,
                            pCenter.x - 12.0f,
                            pCenter.y,
                            270.0f,
                            kSecondaryColorChannel,
                            kGlowColorChannel,
                            -5,
                            -5,
                            0.92f
                        );
                        builder.appendObject(
                            style.edgeLineObjectID,
                            pCenter.x + 12.0f,
                            pCenter.y,
                            90.0f,
                            kSecondaryColorChannel,
                            kGlowColorChannel,
                            -5,
                            -5,
                            0.92f
                        );
                    }
                }
            }
        }

        if (builder.count() == 0) {
            return result;
        }

        std::string objString = builder.str();
        CCArray* created = editorLayer->createObjectsFromString(objString, false, false);
        if (!created || created->count() == 0) {
            return result;
        }

        // Enforce non-touch safety and dedicated editor layer on every instantiated object.
        for (auto* obj : CCArrayExt<GameObject*>(created)) {
            if (!obj) continue;
            obj->m_isNoTouch = true;
            obj->m_editorLayer = targetLayer;
        }

        // Register single-step Ctrl+Z undo support for the entire decoration batch.
        if (auto* undoObj = UndoObject::createWithArray(created, UndoCommand::Paste)) {
            editorLayer->addToUndoList(undoObj, false);
        }

        if (editorUI) {
            editorUI->updateButtons();
        }

        result.objectsCreated = static_cast<int>(created->count());
        return result;
    }
}

class AutoDecoColorPopup : public geode::Popup {
protected:
    ccColor3B m_color{255, 255, 255};
    std::function<void(ccColor3B)> m_onApply;
    CCLayerColor* m_previewSwatch = nullptr;
    CCLabelBMFont* m_rgbLabel = nullptr;

    void refreshPreview() {
        if (m_previewSwatch) {
            m_previewSwatch->setColor(m_color);
        }
        if (m_rgbLabel) {
            m_rgbLabel->setString(fmt::format("R: {}  G: {}  B: {}", m_color.r, m_color.g, m_color.b).c_str());
        }
    }

    SliderNode* createChannelSlider(char const* prefix, uint8_t initialValue, float yOffset, std::function<void(uint8_t)> onChange) {
        auto* label = CCLabelBMFont::create(prefix, "bigFont.fnt");
        label->setScale(0.42f);
        m_mainLayer->addChildAtPosition(label, Anchor::Center, {-98.0f, yOffset});

        auto* slider = SliderNode::create(
            [this, onChange = std::move(onChange)](float value) {
                uint8_t byteVal = static_cast<uint8_t>(std::clamp(std::lround(value * 255.0f), 0L, 255L));
                onChange(byteVal);
                this->refreshPreview();
            },
            false
        );
        slider->setScale(0.75f);
        slider->setValue(static_cast<float>(initialValue) / 255.0f);
        m_mainLayer->addChildAtPosition(slider, Anchor::Center, {18.0f, yOffset});
        return slider;
    }

    bool init(ccColor3B initialColor, std::string const& title, std::function<void(ccColor3B)> onApply) {
        if (!Popup::init(270.0f, 200.0f)) {
            return false;
        }

        m_color = initialColor;
        m_onApply = std::move(onApply);
        this->setTitle(title);

        auto* swatchFrame = CCScale9Sprite::create("square02_001.png");
        swatchFrame->setContentSize({52.0f, 26.0f});
        swatchFrame->setOpacity(140);
        m_mainLayer->addChildAtPosition(swatchFrame, Anchor::Center, {-74.0f, 52.0f});

        m_previewSwatch = CCLayerColor::create({m_color.r, m_color.g, m_color.b, 255}, 46.0f, 20.0f);
        m_previewSwatch->ignoreAnchorPointForPosition(false);
        m_previewSwatch->setAnchorPoint({0.5f, 0.5f});
        m_mainLayer->addChildAtPosition(m_previewSwatch, Anchor::Center, {-74.0f, 52.0f});

        m_rgbLabel = CCLabelBMFont::create("", "chatFont.fnt");
        m_rgbLabel->setScale(0.75f);
        m_mainLayer->addChildAtPosition(m_rgbLabel, Anchor::Center, {34.0f, 52.0f});
        this->refreshPreview();

        this->createChannelSlider("R", m_color.r, 16.0f, [this](uint8_t v) { m_color.r = v; });
        this->createChannelSlider("G", m_color.g, -12.0f, [this](uint8_t v) { m_color.g = v; });
        this->createChannelSlider("B", m_color.b, -40.0f, [this](uint8_t v) { m_color.b = v; });

        auto* applySpr = ButtonSprite::create("Apply", "goldFont.fnt", "GJ_button_01.png", 0.7f);
        auto* applyBtn = CCMenuItemSpriteExtra::create(applySpr, this, menu_selector(AutoDecoColorPopup::onApplyPressed));

        auto* menu = CCMenu::create();
        menu->setPosition({0.0f, 0.0f});
        menu->addChild(applyBtn);
        m_mainLayer->addChildAtPosition(menu, Anchor::Bottom, {0.0f, 24.0f});

        return true;
    }

    void onApplyPressed(CCObject*) {
        if (m_onApply) {
            m_onApply(m_color);
        }
        this->onClose(nullptr);
    }

public:
    static AutoDecoColorPopup* create(
        ccColor3B initialColor,
        std::string const& title,
        std::function<void(ccColor3B)> onApply
    ) {
        auto* ret = new AutoDecoColorPopup();
        if (ret && ret->init(initialColor, title, std::move(onApply))) {
            ret->autorelease();
            return ret;
        }
        CC_SAFE_DELETE(ret);
        return nullptr;
    }
};

class AutoDecoPopup : public geode::Popup {
protected:
    Ref<EditorUI> m_editorUI = nullptr;
    std::size_t m_styleIndex = 0;
    ccColor3B m_primaryColor = kStyles[0].defaultPrimary;
    ccColor3B m_secondaryColor = kStyles[0].defaultSecondary;
    bool m_addPillars = true;
    int m_requestedLayer = 0; // 0 = Auto (next free), 1..10 = explicit

    CCLabelBMFont* m_styleNameLabel = nullptr;
    CCLabelBMFont* m_styleCounterLabel = nullptr;
    CCLabelBMFont* m_styleDescLabel = nullptr;
    CCLabelBMFont* m_layerLabel = nullptr;
    CCSprite* m_primaryActiveSwatch = nullptr;
    CCSprite* m_secondaryActiveSwatch = nullptr;

    void syncStyleUI() {
        auto const& style = kStyles[m_styleIndex];
        if (m_styleNameLabel) {
            m_styleNameLabel->setString(style.name);
        }
        if (m_styleCounterLabel) {
            m_styleCounterLabel->setString(fmt::format("{} / {}", m_styleIndex + 1, kStyles.size()).c_str());
        }
        if (m_styleDescLabel) {
            m_styleDescLabel->setString(style.subtitle);
        }
    }

    void syncColorSwatches() {
        if (m_primaryActiveSwatch) {
            m_primaryActiveSwatch->setColor(m_primaryColor);
        }
        if (m_secondaryActiveSwatch) {
            m_secondaryActiveSwatch->setColor(m_secondaryColor);
        }
    }

    void syncLayerLabel() {
        if (!m_layerLabel) return;
        if (m_requestedLayer <= 0) {
            m_layerLabel->setString("Layer: Auto");
        } else {
            m_layerLabel->setString(fmt::format("Layer: {}", m_requestedLayer).c_str());
        }
    }

    void buildColorRow(
        char const* labelText,
        float yOffset,
        bool isPrimary,
        CCMenu* parentMenu
    ) {
        auto* rowTitle = CCLabelBMFont::create(labelText, "bigFont.fnt");
        rowTitle->setScale(0.38f);
        rowTitle->setAnchorPoint({0.0f, 0.5f});
        m_mainLayer->addChildAtPosition(rowTitle, Anchor::Center, {-190.0f, yOffset});

        auto* activeSpr = CCSprite::createWithSpriteFrameName("GJ_colorBtn_001.png");
        activeSpr->setScale(0.62f);
        if (isPrimary) {
            m_primaryActiveSwatch = activeSpr;
        } else {
            m_secondaryActiveSwatch = activeSpr;
        }

        auto* activeBtn = CCMenuItemSpriteExtra::create(
            activeSpr,
            this,
            isPrimary
                ? menu_selector(AutoDecoPopup::onCustomPrimaryColor)
                : menu_selector(AutoDecoPopup::onCustomSecondaryColor)
        );
        activeBtn->setPosition({-88.0f, yOffset});
        parentMenu->addChild(activeBtn);

        for (std::size_t i = 0; i < kPresetColors.size(); ++i) {
            auto* swatch = CCSprite::createWithSpriteFrameName("GJ_colorBtn_001.png");
            swatch->setScale(0.54f);
            swatch->setColor(kPresetColors[i]);

            auto* btn = CCMenuItemSpriteExtra::create(
                swatch,
                this,
                isPrimary
                    ? menu_selector(AutoDecoPopup::onPresetPrimaryColor)
                    : menu_selector(AutoDecoPopup::onPresetSecondaryColor)
            );
            btn->setTag(static_cast<int>(i));
            btn->setPosition({-44.0f + static_cast<float>(i) * 28.0f, yOffset});
            parentMenu->addChild(btn);
        }

        auto* rgbSpr = ButtonSprite::create("RGB", "bigFont.fnt", "GJ_button_04.png", 0.45f);
        rgbSpr->setScale(0.65f);
        auto* rgbBtn = CCMenuItemSpriteExtra::create(
            rgbSpr,
            this,
            isPrimary
                ? menu_selector(AutoDecoPopup::onCustomPrimaryColor)
                : menu_selector(AutoDecoPopup::onCustomSecondaryColor)
        );
        rgbBtn->setPosition({146.0f, yOffset});
        parentMenu->addChild(rgbBtn);
    }

    bool init(EditorUI* editorUI) {
        if (!Popup::init(430.0f, 296.0f)) {
            return false;
        }

        m_editorUI = editorUI;
        this->setTitle("Auto Deco");

        // Style card container
        auto* styleBox = CCScale9Sprite::create("square02_001.png");
        styleBox->setContentSize({390.0f, 74.0f});
        styleBox->setOpacity(115);
        m_mainLayer->addChildAtPosition(styleBox, Anchor::Center, {0.0f, 66.0f});

        m_styleNameLabel = CCLabelBMFont::create("", "goldFont.fnt");
        m_styleNameLabel->setScale(0.75f);
        m_mainLayer->addChildAtPosition(m_styleNameLabel, Anchor::Center, {0.0f, 80.0f});

        m_styleCounterLabel = CCLabelBMFont::create("", "bigFont.fnt");
        m_styleCounterLabel->setScale(0.36f);
        m_styleCounterLabel->setColor({185, 195, 225});
        m_mainLayer->addChildAtPosition(m_styleCounterLabel, Anchor::Center, {0.0f, 60.0f});

        m_styleDescLabel = CCLabelBMFont::create("", "chatFont.fnt");
        m_styleDescLabel->setScale(0.70f);
        m_styleDescLabel->setColor({210, 215, 235});
        m_mainLayer->addChildAtPosition(m_styleDescLabel, Anchor::Center, {0.0f, 43.0f});

        // Centered menu relative to m_mainLayer center so coordinates align with addChildAtPosition.
        auto* menu = CCMenu::create();
        menu->setPosition({0.0f, 0.0f});
        m_mainLayer->addChildAtPosition(menu, Anchor::Center, {0.0f, 0.0f});

        auto* prevStyleSpr = CCSprite::createWithSpriteFrameName("GJ_arrow_01_001.png");
        prevStyleSpr->setScale(0.72f);
        auto* prevStyleBtn = CCMenuItemSpriteExtra::create(prevStyleSpr, this, menu_selector(AutoDecoPopup::onPrevStyle));
        prevStyleBtn->setPosition({-166.0f, 66.0f});
        menu->addChild(prevStyleBtn);

        auto* nextStyleSpr = CCSprite::createWithSpriteFrameName("GJ_arrow_01_001.png");
        nextStyleSpr->setFlipX(true);
        nextStyleSpr->setScale(0.72f);
        auto* nextStyleBtn = CCMenuItemSpriteExtra::create(nextStyleSpr, this, menu_selector(AutoDecoPopup::onNextStyle));
        nextStyleBtn->setPosition({166.0f, 66.0f});
        menu->addChild(nextStyleBtn);

        // Color rows container
        auto* colorBox = CCScale9Sprite::create("square02_001.png");
        colorBox->setContentSize({390.0f, 76.0f});
        colorBox->setOpacity(115);
        m_mainLayer->addChildAtPosition(colorBox, Anchor::Center, {0.0f, -18.0f});

        this->buildColorRow("Primary:", -2.0f, true, menu);
        this->buildColorRow("Secondary:", -34.0f, false, menu);

        // Options row (Pillars toggle + Target Layer selector)
        auto* pillarToggle = CCMenuItemToggler::createWithStandardSprites(
            this,
            menu_selector(AutoDecoPopup::onTogglePillars),
            0.65f
        );
        pillarToggle->toggle(m_addPillars);
        pillarToggle->setPosition({-172.0f, -76.0f});
        menu->addChild(pillarToggle);

        auto* pillarLabel = CCLabelBMFont::create("Add Pillars", "bigFont.fnt");
        pillarLabel->setScale(0.38f);
        pillarLabel->setAnchorPoint({0.0f, 0.5f});
        m_mainLayer->addChildAtPosition(pillarLabel, Anchor::Center, {-152.0f, -76.0f});

        auto* prevLayerSpr = CCSprite::createWithSpriteFrameName("GJ_arrow_02_001.png");
        prevLayerSpr->setScale(0.55f);
        auto* prevLayerBtn = CCMenuItemSpriteExtra::create(prevLayerSpr, this, menu_selector(AutoDecoPopup::onPrevLayer));
        prevLayerBtn->setPosition({44.0f, -76.0f});
        menu->addChild(prevLayerBtn);

        m_layerLabel = CCLabelBMFont::create("", "bigFont.fnt");
        m_layerLabel->setScale(0.38f);
        m_mainLayer->addChildAtPosition(m_layerLabel, Anchor::Center, {104.0f, -76.0f});

        auto* nextLayerSpr = CCSprite::createWithSpriteFrameName("GJ_arrow_02_001.png");
        nextLayerSpr->setFlipX(true);
        nextLayerSpr->setScale(0.55f);
        auto* nextLayerBtn = CCMenuItemSpriteExtra::create(nextLayerSpr, this, menu_selector(AutoDecoPopup::onNextLayer));
        nextLayerBtn->setPosition({164.0f, -76.0f});
        menu->addChild(nextLayerBtn);

        // Decorate Level CTA button
        auto* decorateSpr = ButtonSprite::create("Decorate Level", "goldFont.fnt", "GJ_button_01.png", 0.78f);
        auto* decorateBtn = CCMenuItemSpriteExtra::create(decorateSpr, this, menu_selector(AutoDecoPopup::onDecorateLevel));
        decorateBtn->setPosition({0.0f, -114.0f});
        menu->addChild(decorateBtn);

        this->syncStyleUI();
        this->syncColorSwatches();
        this->syncLayerLabel();

        return true;
    }

    void onPrevStyle(CCObject*) {
        m_styleIndex = (m_styleIndex == 0) ? (kStyles.size() - 1) : (m_styleIndex - 1);
        m_primaryColor = kStyles[m_styleIndex].defaultPrimary;
        m_secondaryColor = kStyles[m_styleIndex].defaultSecondary;
        this->syncStyleUI();
        this->syncColorSwatches();
    }

    void onNextStyle(CCObject*) {
        m_styleIndex = (m_styleIndex + 1) % kStyles.size();
        m_primaryColor = kStyles[m_styleIndex].defaultPrimary;
        m_secondaryColor = kStyles[m_styleIndex].defaultSecondary;
        this->syncStyleUI();
        this->syncColorSwatches();
    }

    void onPresetPrimaryColor(CCObject* sender) {
        auto* item = static_cast<CCMenuItemSpriteExtra*>(sender);
        auto idx = static_cast<std::size_t>(item->getTag());
        if (idx < kPresetColors.size()) {
            m_primaryColor = kPresetColors[idx];
            this->syncColorSwatches();
        }
    }

    void onPresetSecondaryColor(CCObject* sender) {
        auto* item = static_cast<CCMenuItemSpriteExtra*>(sender);
        auto idx = static_cast<std::size_t>(item->getTag());
        if (idx < kPresetColors.size()) {
            m_secondaryColor = kPresetColors[idx];
            this->syncColorSwatches();
        }
    }

    void onCustomPrimaryColor(CCObject*) {
        auto* picker = AutoDecoColorPopup::create(
            m_primaryColor,
            "Primary Color",
            [this](ccColor3B chosen) {
                m_primaryColor = chosen;
                this->syncColorSwatches();
            }
        );
        if (picker) picker->show();
    }

    void onCustomSecondaryColor(CCObject*) {
        auto* picker = AutoDecoColorPopup::create(
            m_secondaryColor,
            "Secondary Color",
            [this](ccColor3B chosen) {
                m_secondaryColor = chosen;
                this->syncColorSwatches();
            }
        );
        if (picker) picker->show();
    }

    void onTogglePillars(CCObject* sender) {
        auto* toggler = static_cast<CCMenuItemToggler*>(sender);
        // CCMenuItemToggler reports state before toggle completes inside the callback.
        m_addPillars = !toggler->isToggled();
    }

    void onPrevLayer(CCObject*) {
        m_requestedLayer = (m_requestedLayer <= 0) ? 10 : (m_requestedLayer - 1);
        this->syncLayerLabel();
    }

    void onNextLayer(CCObject*) {
        m_requestedLayer = (m_requestedLayer >= 10) ? 0 : (m_requestedLayer + 1);
        this->syncLayerLabel();
    }

    void onDecorateLevel(CCObject*) {
        auto* editorLayer = LevelEditorLayer::get();
        if (!editorLayer) {
            Notification::create("LevelEditorLayer unavailable.", NotificationIcon::Error)->show();
            return;
        }

        auto res = runAutoDecoration(
            editorLayer,
            m_editorUI,
            kStyles[m_styleIndex],
            m_primaryColor,
            m_secondaryColor,
            m_addPillars,
            m_requestedLayer
        );

        if (res.clustersFound == 0) {
            Notification::create("No solid 30x30 blocks found to decorate.", NotificationIcon::Warning)->show();
            return;
        }
        if (res.objectsCreated == 0) {
            Notification::create("All decoration objects already exist here.", NotificationIcon::Info)->show();
            return;
        }

        Notification::create(
            fmt::format(
                "Decorated {} structures ({} objects on Layer {})",
                res.clustersFound,
                res.objectsCreated,
                res.targetLayer
            ),
            NotificationIcon::Success
        )->show();

        this->onClose(nullptr);
    }

public:
    static AutoDecoPopup* create(EditorUI* editorUI) {
        auto* ret = new AutoDecoPopup();
        if (ret && ret->init(editorUI)) {
            ret->autorelease();
            return ret;
        }
        CC_SAFE_DELETE(ret);
        return nullptr;
    }
};

class $modify(AutoDecoEditorUI, EditorUI) {
    bool init(LevelEditorLayer* editorLayer) {
        if (!EditorUI::init(editorLayer)) {
            return false;
        }

        auto* btnSprite = ButtonSprite::create("Auto\nDeco", 34, true, "bigFont.fnt", "GJ_button_05.png", 32.0f, 0.36f);
        auto* autoDecoBtn = CCMenuItemSpriteExtra::create(
            btnSprite,
            this,
            menu_selector(AutoDecoEditorUI::onAutoDeco)
        );
        autoDecoBtn->setID("auto-deco-button"_spr);

        if (auto* undoMenu = this->getChildByID("undo-menu")) {
            undoMenu->addChild(autoDecoBtn);
            undoMenu->updateLayout();
        } else {
            auto winSize = CCDirector::sharedDirector()->getWinSize();
            auto* fallbackMenu = CCMenu::create();
            fallbackMenu->setID("auto-deco-fallback-menu"_spr);
            fallbackMenu->setPosition({110.0f, winSize.height - 24.0f});
            fallbackMenu->addChild(autoDecoBtn);
            this->addChild(fallbackMenu, 10);
        }

        return true;
    }

    void onAutoDeco(CCObject*) {
        if (auto* popup = AutoDecoPopup::create(this)) {
            popup->show();
        }
    }
};