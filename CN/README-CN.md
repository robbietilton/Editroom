# Editroom 中文版（Editroom CN）

[robbietilton/Editroom](https://github.com/robbietilton/Editroom) 的中文版：界面全部中文化，其余与上游一致。

## 装好的在哪

`/Applications/Editroom CN.app`，和原版 `/Applications/Editroom.app` 并存，互不影响：

- 独立的 bundle id（`com.wonderassembly.EditroomCN`），设置、恢复文件各管各的。
- 双击 `.room` 文件默认还是用原版打开；右键“打开方式”里能选中文版。
- 第一次打开时，macOS 会重新询问访问外接磁盘、桌面等文件夹的权限。
- 菜单栏里的“文件 / 编辑 / 显示 / 窗口 / 帮助”和它们的系统条目（撤销、拷贝、粘贴、存储面板）是 macOS 和 SwiftUI 自己的文案：`CN/Info-CN.plist` 把应用声明为简体中文，它们就跟着变中文。

## 从源码构建

不需要 Xcode，只需要命令行工具（`xcrun swiftc`），不联网：

```
scripts/build-cn.sh            构建到 build/Editroom CN.app
scripts/build-cn.sh --install  构建并替换 /Applications/Editroom CN.app
scripts/build-cn.sh --english  界面保持英文的构建，用来分清是翻译的问题还是构建的问题
```

大约 3 分钟。图标和强调色取自已安装的原版里编译好的 `Assets.car`：Xcode 独有的 actool，命令行工具里没有。

## 翻译是怎么做的

源码保持英文。构建时把 `Editroom/` 拷到 `build/cn-src/`，`CN/apply_translations.py` 按 `CN/translations/*.txt` 替换字符串字面量，再编译。所以合并上游更新不会冲突，新出现的英文会在构建末尾的报告里露出来。

- 表的格式：一行 `=== English`，下一行是中文，两行都按 Swift 源码里引号之间的写法写，插值 `\(…)` 原样保留。
- `=== @UI/* English` 只在匹配的文件里替换，用于一个短语在别处另有所指的时候：本地模式用来识别要求的英文关键词、发给 Claude 的提示词里的一行。
- 不翻译：发给模型的提示词、英文关键词表、JSON 键、文件名、XML、给 AI 代理的 MCP 消息。
- `python3 CN/apply_translations.py --report` 列出还没翻译的字面量；构建末尾列出表里再也找不到的词条，那是上游改了措辞。

## 和上游不同的地方

都是编译条件，用 Xcode 打开 `Editroom.xcodeproj` 构建时都不成立，行为和上游一样：

1. `App/Updates.swift`、`App/UpdateDriver.swift`：没有 Sparkle 时（`#if canImport(Sparkle)`）用一个什么都不做的 `Updates` 代替。中文版没有更新源，否则自动更新会装回英文的官方版。要更新：`git fetch upstream && git merge upstream/main`，补翻译，重新构建。
2. `Magic/LocalBrain.swift`：`NO_GENERABLE_MACROS` 时不编译 `RecipeOut`。`@Generable` 和 `@Guide` 的编译器插件只随 Xcode 发放。影响：中文版里“本地”模式不能用苹果智能去读一段自由描述，会提示改用 Claude 或 ChatGPT；靠关键词的本地功能不受影响。
3. `Engine/SceneTags.swift`：`NO_SDK_27` 时不编译用苹果智能给画面打标签的那一段，它要 macOS 27 的 SDK。画面标签仍由 Vision 提供。
4. `App/SelfTest.swift`：补了 `import VideoToolbox`，Xcode 27 的 SDK 恰好间接导出了它，Xcode 26 的没有。
5. `Model/EditorModel.swift`：`EDITROOM_CN` 时恢复文件名带 “CN”，和原版的互不覆盖：两个应用共用 `Editroom/Recovery` 文件夹，而一个空的标签页会清掉同名的恢复文件。
6. `MCP/AgentConnect.swift`：上游每次启动，都把 AI 应用手里的启动脚本（`Agents/editroom-mcp`、`Agents/antigravity/editroom-mcp`）改成指向当前运行的这一份，为了 Editroom 挪了位置后它们还能启动它。`EDITROOM_CN` 时不做这一步：中文版启动不动这两个脚本，Antigravity 和 Codex 照旧启动原版。在中文版的设置里主动“连接”Codex 或 Antigravity 时，脚本会指向中文版，原版下次启动时改回。

## 已知限制

- 灵感菜单里的示例提示词是英文。它们会原样填进输入框，本地模式靠里面的英文关键词来认出要求。
- 本地模式只认英文关键词；用中文描述要改什么，需要 Claude、ChatGPT 或 Gemini。
- 两个应用共用 `~/Library/Application Support/Editroom/` 下的缓存（缩略图、转写、画面分析）。在中文版里打开“允许 AI 应用在 Editroom 里剪辑”，改写的是和原版同一份代理连接配置。
- 调色预设的名字（Warm film 这些）保持英文，Claude 是按名字选它们的。
- AI 代理（ZCode、Claude Code、Antigravity、Codex）连的是同一个本地端口：只开着一个版本时连的就是它，两个都开着时连的是先打开的那个。
