<a id="zh"></a>

# HALF CAM

<p>
  <img src="docs/store/icon/AppIcon-180.png" width="96" height="96" alt="HALF CAM icon">
</p>

**简体中文** · [English](#english)

装在 iPhone 和 iPad 里的半格胶片机。装卷、过片、拍摄，把揭晓留给暗房。

> 拍满一卷，再见照片。相邻两格，拼成日常的一页。

[项目主页](https://xuyue1998.github.io/halfcam/) · [源代码](https://github.com/xuyue1998/halfcam) · [隐私政策](https://xuyue1998.github.io/halfcam/privacy.html)

**2.6.12（Build 15）公开源码** · 不含摄影样片、投稿人信息和签名团队配置。默认不上传使用统计。如需接入自己的 Amplitude 项目，请在 AppInfo.plist 中配置 AmplitudeAPIKey。

## 拍一卷的过程

1. **装卷**：选定胶片、格数、颗粒、相纸等设置，装入机身。
2. **过片**：转动过片轮，上卷后再按快门；每拍一格，都要再次过片。
3. **拍摄**：显影前不回看成片。MX 第二次曝光时可临时叠加首曝参考。取景器默认不叠加胶片色彩。
4. **倒片与显影**：拍满后倒片，送入暗房，等待取件，再揭晓负片与成片。
5. **保存**：相邻两格组成对页，也可单格导出到系统相册。

首次使用提供 **2 格体验卷**，送洗后约等 5 秒即可取件。可随时暂停，在机身设置里继续。体验卷不占装卷额度。普通胶卷的等待时间随格数变化，加急券可以跳过等待，实际显影仍需要时间。

新增彩色负片 **Kumi 400**，可搭配五种相纸。现在共有 26 款胶卷、71 种胶卷与相纸组合。使用黑白卷时，取景器仍显示彩色画面，显影后得到黑白照片。

从 2.6.10 起，老用户首次回到空闲相机时会看到一次「重新认识 HALF CAM」。可直接使用相机，也可开始或继续教学。选择教学会重新显示操作提示，保留原来的进阶提示开关和隐私选择。暂停或完成教学后会回到原来的胶卷。调试版在「机身设置 → 关于 → 测试」提供老用户引导预览，预览不会启动教学。

**严格模式默认开启**。在机身设置中更改后，对当前正式卷立即生效。开启时，未拍满前不允许卸卷。关闭后可以确认提前卸卷，剩余格数作废，已使用的装卷额度不退还。

## 功能

| 模块 | 当前功能 |
|---|---|
| 相机 | 3:4 半格取景、拟物机身、过片轮、倒片旋钮、计数窗、声音与触感 |
| 拍摄控制 | A / M 模式、ISO、快门、对焦与曝光补偿，光圈、微距和 ProRAW 可用性由设备决定 |
| 胶片 | 彩色、反转、电影、黑白；装卷时选择风格及可用参数，显影后不可更换 |
| 暗房 | 显影等待、负片与成片揭晓、加急券、取件通知及实时活动 |
| 相册 | 按胶卷浏览、跨卷选片夹、对页与单格导出、可选片边、自动导出、删除本机胶卷 |
| 语言 | 简体中文、繁體中文、English、日本語、한국어，可跟随系统 |

通知、实时活动以及部分相机能力需要系统支持，并受设备和权限设置影响。

### 机身与翻新

轻点顶部铭牌，在「机身设置」查看当前机身的累计快门。轻点「机身信息」展开记录，可切换「快门与拨轮」和「铭牌」特写。出现磨损后，轻点「对比出厂状态」查看原貌，再点「查看当前机身」返回。展开「其他机身记录」可查看另外两台的履历和全部机身快门合计。首次快门以第一次成功保存的曝光为准，没有历史日期时显示「未记录」。两次曝光合成一格才算一次完成的双曝。

新机与翻新后的前 36 次快门保持原貌。之后，快门、握持处和金属边角会渐渐留下痕迹。拨轮、倒片旋钮、A/M、MX 和装卸卷键按各自的使用次数变化。旧版本保留已有快门记录，五项独立操作从升级后开始计数。可在「机身信息」中翻新当前机身，保留编号、首次快门、累计快门、累计过片和完成双曝次数。翻新只清除当前机身的磨损和局部使用习惯，无法撤销。机身历史默认只保存在本机。拨轮保留八个起手方向的历史计数，新过片额外按 18 个齿位累计手指带动的行程权重。松手后的惯性和回弹不算摩擦。快门在成功保存后累计九宫格分区次数，曝光补偿按方向计数。不保存触摸坐标、轨迹或速度。

在机身特写中横向擦过快门、拨轮或铭牌，可以分区清除浮尘和油印。「清洁机身」可一次清理全部区域。两种方式都保留掉漆、氧化和握持处的长期光泽。清洁会随机身历史同步。金属氧化从首次使用或翻新后第一次曝光起按天变化，缺少日期的旧记录从下一次曝光起算。快门与过片的声音和触感也会逐渐变柔，仍遵循声音与触感设置。

可在各台设备的「机身信息」开启「同步机身记录到 iCloud」。在同一账户下，三个版本的机身分别沿用最先加入同步的编号，按设备合并快门、过片、双曝、首次快门和局部接触计数。翻新也会同步，未收到翻新通知的离线设备之后只补入累计记录，旧磨损不会重新出现。关闭后只显示本机贡献，云端记录保留。换账户后需重新开启。此功能不传照片，也不能替代胶卷备份。

### 照片与数据

- **新安装默认关闭自动导出**，升级保留原设置。开启后，后续显影完成的正式卷会自动保存到系统相册。保存需要相册添加权限。
- 相册默认只显示胶卷。手机上点胶卷旁的网格，或在查看器点页码，可从整卷跳到指定对页。
- 在「机身设置 > 实验功能」可独立开启「照片」和「精选」，两项默认关闭，仅在本机生效。任一视图都可跨卷浏览，点月份切换月份，点照片查看单格。关闭「精选」会隐藏爱心和精选页，保留收藏记录。
- 右上角可搜索卷名或胶片型号，按拍摄月份或日期范围、圈选、选片夹、胶片类型、型号、相纸和整卷导出状态组合筛选。日期按每格拍摄地时间计算。胶卷会定位到第一张符合条件的照片，金色短线标出匹配格，其他格保留在原处。胶卷默认按最近显影排序，照片与精选默认按最近拍摄排序。两组排序分别保留，筛选条件仅当次有效。
- 长按相册里的底片可加入选片夹，也可以点卷旁「…」里的「加入选片夹」，逐格跨卷选片，点「完成」查看。相册里的接触印样还可以一次加入所有圈选格。夹子里有照片时，相册卷数右侧显示入口和张数。
- 在选片夹里点照片按选片顺序浏览，点「查看原卷」回到原卷对应格。「整理」可拖动排序、移除或清空。选片夹只在本机记住照片引用和顺序，移除照片会保留原卷、圈选和精选。「逐张导出」可以保留片边或选择净片，分享全部照片，保存时跳过已经单独导出的格。
- 选片夹最多夹入 36 张，重复照片只计一次。剩余位置不足时，整批圈选不会部分加入。夹内浏览和整夹分享使用相同排版，最多 36 张都放在同一块背光观片台上。「观片镜」可拖动放大，也可轻点另一格将镜头移过去。点「分享整夹」可预览、保存或分享一张最多包含 36 格的 JPEG，满夹时排成六行六列，保留片边和原格号，移除观片镜与操作控件。原照片的导出记录保持不变。
- 开启「精选」后，轻点爱心收藏当前单格。未选格时会收藏整个对页，两格都已收藏时再点会同时移除。精选与接触印样圈选独立。精选批量导出只保存当前筛选范围中未单独导出的照片，已保存对页不等于已保存单格。
- 胶卷旁的「…」可命名或归档已显影的正式卷。归档包含底片、成片和参数，不包含预览、会员或额度。设置至少 8 位密码并保存到「文件」，忘记密码无法恢复。若要在卸载后保留归档，请保存到应用目录之外。
- 在机身设置中点「恢复单卷归档」，选择 `.halfcam` 文件并输入密码。已有同一卷时不会覆盖，恢复后的系统相册导出记录从零开始。
- 在胶卷旁的「…」中随时打开「整卷接触印样」，也可以从导出预览或取件袋进入。圈选和红蜡笔批注随卷保存。撤一笔只影响本页，清除圈选会覆盖整卷，清除后可撤销。印样胶条初始沿用卷标，后续编辑只改印样。分享时可分别隐藏选片笔迹和胶条，选择原版印样、暗房工作台或主图与印样。长卷两页共用所选主图。印样不改变照片导出进度。
- 删除前会按对页和末尾单格提示未导出的数量，可先导出。导出不会自动删除胶卷。文件清理失败会在下次启动时重试，也可从设置手动重试。
- 在相册可手动导出单格、对页或整卷。设置里的「导出剩余照片」会跳过已经保存的对页和末尾单格。
- 不带片边时，单格为 **3:4**，对页为 **3:2**。保留片边时，单格为 **19:30**，对页为 **19:15**。
- 胶卷默认保存在本机。新安装后，第一卷正式胶卷显影取件时提示选择自动备份和机身同步。两项预先勾选，选择「稍后再说」不会开启，也不再弹出。在机身设置的「备份与迁移」创建加密全库文件，或开启自动备份，由应用在 iCloud 云盘的 HALF CAM 文件夹中创建备份目录。换机前请确认「文件」已同步，并妥善保管密码。
- **删除 App 会删除其中的全部胶片与照片。** 已导出到系统相册的副本不受影响，请提前保存想保留的照片。

## 摄影委托与半格接龙

轻点机身铭牌，在「机身设置 > 实验功能」开启「摄影委托」（默认关闭，仅本机）。装卷时点「摄影委托」选择整卷主题或半格接龙，默认自由拍摄。过片后短暂显示提示，轻点计数窗可重读、暂停或恢复。暂停时照常按拍摄格数推进，双曝完成后才算一格。接龙可以自己拍，也可以传递同一台设备轮流拍。每套六对，之后自由拍摄。取件后轻点查看器的顶部铭牌可重读当前照片的题目。

## MX 二次曝光

正式卷过片后，轻点机身 **MX**，在同一格按两次快门。第一次拍完无需过片。首曝参考默认隐藏。点取景器左上角的 **MX 2/2** 显示淡淡的首曝原片，再点隐藏。参考图只用于对位，不参与显影。切到后台或拍完这一格后自动隐藏。再点机身 **MX** 可以选择只保留第一张。

## 四目立体冲印

在相册对页点选一格，或放大单格，打开「四目立体冲印」。首次按需从 Apple 下载约 46 MB 的深度模型。照片始终在本机处理。点选想固定的主体，预览四个模拟视角。可保存 4 秒 MP4、GIF、四联底片，会员还可保存实况照片。单张估深会在遮挡、发丝和透明物体附近产生误差。

预览不限次。每月相纸额度按本机、自然月计数，每格首次成功保存消耗一枚。跨格式、跨月再次保存同一格不重复计数。月中升级沿用当月已用数。立体冲印不改变原片、对页导出状态和加急券。每月用量和冲印记录不随整卷归档或图库备份转移。加购立体相纸每包 5 枚，月额度用完后才扣除。换机前在旧设备更新、开启 iCloud 云盘并联网打开应用，在新设备登录同一 iCloud 账户并核对未用余额后再清除旧设备。

## 免费与会员

| 权益 | 免费 | 年卡 | 买断 |
|---|---|---|---|
| 每月可装卷数 | 3 卷 | 9 卷 | 不限 |
| 可选格数 | 12 | 12 / 24 / 36 | 12 / 24 / 36 / 54 / 72 |
| 每月立体相纸 | 2 枚 | 30 枚 | 不限 |
| 净片、黑金齿孔 | 支持 | 支持 | 支持 |
| 幅度、转速、象牙明信片、光栅立体、蓝印相纸与实况照片 | — | 支持 | 支持 |
| 每月赠加急券 | 1 张 | 3 张 | 6 张 |
| 付费方式 | 免费使用 | 按年自动续订 | 一次性购买 |

- 三档都保留显影等待；每张加急券可跳过一卷的等待。
- 每月赠券于次月初失效，购买的加急券不过期；开启 iCloud 后可同步购买券余量。
- 实际价格以 App 内商店显示为准，支持恢复购买。

## 光谱显影

在 iOS 27 或更高版本上，暗房会优先用 Apple RAW 9 解码兼容的 ProRAW 照片。

显影使用 [SpektraLab](https://github.com/JamesQiu2005/SpektraLab) 光谱引擎，胶片与相纸光谱数据来自 [spektrafilm](https://github.com/andreavolpato/spektrafilm)。

Swift 通过 C ABI 接入引擎。工程已启用 `SPEKTRA_ENGINE=1`；引擎处理失败时不使用 LUT 替代。接入与重编说明见 [`SPEKTRA.md`](SPEKTRA.md)。

## 开发与构建

### 环境

- iOS 17 或 iPadOS 17 及以上。标准手机竖屏使用，iPad 支持横竖屏，折叠屏按可用空间调整布局。
- macOS 与完整安装的 Xcode，编译 Mark II 需要 iOS 27.1 或更新的 SDK。
- 当前引擎构建脚本生成真机及模拟器的 **arm64** 库；模拟器开发建议使用 Apple Silicon Mac。
- 真机拍摄、镜头切换、ProRAW、触感与购买流程应在相应设备和测试环境中验证。

### 打开工程

```sh
git clone https://github.com/xuyue1998/halfcam.git
cd halfcam
open HalfCam.xcodeproj
```

在 Xcode 中选择 `HalfCam` scheme 和目标设备。真机运行时，将 App 与 `DevelopLive` 扩展的签名团队改为自己的开发团队，并按需配置 Bundle ID、iCloud 与内购。

本地 StoreKit 测试配置位于 [`HalfCam.storekit`](HalfCam.storekit)，可在 scheme 的运行选项中选用；该配置不会自动更新 App Store Connect。

### 重编光谱引擎

如缺少引擎产物或需要更新本地构建：

```sh
./scripts/fetch-spektralab.sh
./scripts/build-spektra-ios.sh
```

脚本默认使用 `/Applications/Xcode.app/Contents/Developer`；Xcode 位于其他路径时，可通过 `DEVELOPER_DIR` 指定。

当前模拟器库仅含 arm64。在 Apple Silicon Mac 上，如果命令行构建报缺少 x86_64 符号，可明确指定 arm64；同时确认 `DEVELOPER_DIR` 指向完整的 Xcode，而不是 Command Line Tools：

```sh
xcodebuild \
  -project HalfCam.xcodeproj \
  -scheme HalfCam \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/HalfCamDerivedData \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO \
  build
```

### Mark II 原生回归

完成上面的构建后，使用 iOS 17.5 模拟器运行界面和显影测试。显影脚本需要 Python 环境已安装 Pillow。脚本分别新建临时设备，结束后删除，各自使用独立相册与胶卷库。

```sh
APP=/tmp/HalfCamDerivedData/Build/Products/Debug-iphonesimulator/HalfCam.app
python3 scripts/check_mark_ii_simulator.py "$APP"
python3 scripts/check_mark_ii_simulator.py "$APP" --contact-only
python3 scripts/check_mark_ii_simulator.py "$APP" --album-only
python3 scripts/check_develop_simulator.py "$APP" --long-rolls
```

覆盖升级测试使用 `python3 scripts/check_upgrade_simulator.py "$APP_110" "$APP"`，第一个参数为 1.1.0 或 2.0.0 模拟器包。脚本用独立测试库验证三种胶卷状态、照片哈希、导出记录、偏好和加急券。

界面测试覆盖删除前导出、文件清理失败与重启重试、零格和已拍胶卷的严格模式、写入失败重试、跨对页选格导出、体验卷返回和撤销相机权限。关闭严格模式后，还会验证取消卸卷能保留待拍格，确认卸卷会把已拍胶卷送入暗房，已用额度保持不变。显影测试最长覆盖 72 格，验证中断续洗和文件恢复。

### 文案校验

```sh
python3 scripts/check_copy.py
python3 scripts/check_copy.py --inventory
python3 -m doctest scripts/check_copy.py
python3 -m unittest discover -s scripts -p test_check_copy.py
```

五语言术语、权限说明与维护规范见 [`docs/COPY.md`](docs/COPY.md)。文案检查不替代 Xcode 构建和真机测试。

## 项目结构

```text
HalfCam/
├── Camera/       # 相机、取景、装卷与机械交互
├── Film/         # 胶片目录、图像处理与光谱引擎桥接
├── Develop/      # 暗房、取件通知与实时活动管理
├── Album/        # 暗盒、相册、导出与设置
├── Store/        # StoreKit 权益与会员页面
├── Feel/         # 声音与触感
└── Theme/        # 机身材质与视觉样式
DevelopLive/      # 锁屏与灵动岛实时活动扩展
vendor/           # 光谱引擎与依赖
scripts/          # 引擎构建、文案校验与商店物料脚本
docs/             # 项目网站、文案规范、法律页与商店资料
```

## 许可证

HALF CAM 以 [GNU GPL-3.0-or-later](LICENSE) 发布，不含担保。

- SpektraLab 引擎：GPL-3.0-or-later，Hanze Qiu / JamesQiu2005
- 胶片过程模型、测量配置、印片 LUT：CC BY-SA 4.0，Andrea Volpato / spektrafilm

详见 [`NOTICE.md`](NOTICE.md)、[`LICENSE-SPEKTRAFILM.txt`](LICENSE-SPEKTRAFILM.txt)。

对应源码：<https://github.com/xuyue1998/halfcam>

## 法律

- [法律信息](https://xuyue1998.github.io/halfcam/legal.html)
- [隐私政策](https://xuyue1998.github.io/halfcam/privacy.html)

HALF CAM 是独立 App，与任何胶片或相机品牌无关。商店物料与本仓库不使用第三方商标作为卖点。

---

<a id="english"></a>

# HALF CAM

**English** · [简体中文](#zh)

A half-frame film camera for iPhone and iPad. Load, advance, and shoot. Leave the reveal to the darkroom.

> Finish the roll. Then see what you caught. Two frames, one little story.

[Website](https://xuyue1998.github.io/halfcam/) · [Source](https://github.com/xuyue1998/halfcam) · [Privacy](https://xuyue1998.github.io/halfcam/privacy.html)

**2.6.12 (Build 15) source release** · Sample photos, contributor details and signing team settings are excluded. Analytics uploads are disabled unless you supply your own AmplitudeAPIKey in AppInfo.plist.

## How a roll works

1. **Load**: choose your film, frame count, grain, paper, and available settings.
2. **Advance**: turn the winder before pressing the shutter, and again between frames.
3. **Shoot**: finished photos stay hidden until development. An optional overlay helps align a second exposure. The finder does not apply film color by default.
4. **Rewind and develop**: finish the roll, rewind, and send it to the darkroom. Wait to collect it, then reveal the negatives and prints.
5. **Save**: adjacent frames become a spread. You can also export individual frames to Photos.

The first-run experience uses a **2-frame tutorial roll** with an approximately 5-second wait. Regular waits depend on roll length. Rush tickets skip the wait, not the actual image processing.

**Kumi 400** is a new color negative film with five paper choices, bringing the catalog to 26 films and 71 film and paper combinations. The viewfinder stays in color even when shooting black-and-white film. The developed photos remain black and white.

Starting with 2.6.10, returning users get a one-time invitation to start or resume the tour when the camera is idle. Taking the tour replays tips while keeping the existing hint and privacy preferences. Pausing or completing it restores the original roll.

**Strict mode is on by default.** Changes in camera settings apply immediately to the current regular roll. When enabled, even an unexposed roll must be finished before unloading. Turning off strict mode allows early unloading after confirmation. Unused frames are lost and the roll still counts toward your monthly limit.

## Features

| Area | Current features |
|---|---|
| Camera | 3:4 finder, tactile-looking body, advance wheel, rewind knob, counter, sound and haptics |
| Controls | A / M modes, ISO, shutter speed, focus and EV. Aperture control, macro and ProRAW depend on hardware. |
| Film | Color, slide, cine and black-and-white; choose the look and available settings when loading |
| Darkroom | Development waits, negative and print reveals, rush tickets, collection notifications and Live Activities |
| Album | Browse by roll, export spreads or frames, optional film borders, auto-export and local roll deletion |
| Languages | Simplified Chinese, Traditional Chinese, English, Japanese and Korean, with a system-language option |

Notifications, Live Activities and some camera capabilities depend on system support, hardware and permissions.

### Camera finishes and refinishing

Tap the top nameplate to see the current shutter count. Tap the serial number or register to expand the shutter, wheel and nameplate close-ups. Compare the finish with its factory condition, or expand Other camera bodies to view the combined total. The first exposure date is shown only if recorded. Two exposures saved together count as one completed double exposure.

 A new or refinished body stays pristine for 36 exposures. The shutter, grip and metal edges then age gradually. The advance wheel, rewind knob, A/M selector, MX and film latch track their own use. Upgrades retain shutter counts and start tracking the five controls independently. Refinishing the current body keeps its serial number and lifetime shutter count. Body history stays on this installation by default. Successful advances retain the eight starting sectors and accumulate weighted finger travel across 18 teeth. Coasting and spring return add no friction. Successful shutter contacts use a 3 × 3 grid. Exposure adjustments are counted by direction. No touch paths, coordinates or speeds are saved. Swipe horizontally over the shutter, dial or plate in the close-up to remove dust and smudges locally, or use the cleaning button for all three. Cleaning preserves wear and patina and syncs with camera history. Oxidation follows days since first use or first exposure after refinishing. The shutter and advance sounds and haptics soften with wear and respect the existing settings.

Opt into Sync camera history with iCloud on each device. Devices use the first participating camera series and combine activity separately for each finish. Refinishing also syncs. Offline activity from before a device learns of a refinish contributes to lifetime totals only. Turning sync off shows local activity and leaves the cloud copy intact. Enable it again after switching accounts. Photos are excluded. Back up your rolls separately.

### Photos and storage

- Filter rolls by first exposure month, film type, stock and export status. Only the sort order persists across launches.
- Use the roll menu to name a roll or save a developed roll to Files. Keep the password (at least eight characters) and store the file outside the app folder. Choose Restore a roll archive in Settings to import a `.halfcam` file. This restores negatives, prints and settings without overwriting an existing roll. Photos export history is reset. Membership and credits are excluded.
- Open the contact sheet from the roll menu at any time, from export preview or from the print envelope. Circles and pencil strokes stay with the roll. Undo a stroke on the current page, or clear and restore circles across both pages. Editing the tape leaves the original roll label intact. Hide marks and tape independently when sharing. Both pages use the same cover photo in Cover + sheet. Sheet exports leave individual and paired export records unchanged.

- **New installations have auto-export off.** Upgrades preserve your setting. Enabling auto-export applies to future developed rolls, excluding the tutorial. Saving requires permission to add photos.
- Export a frame, spread or entire roll from the album. The batch option in Settings skips previously exported spreads and unpaired final frames.
- Without film borders, single frames are **3:4** and spreads are **3:2**. With film borders, the ratios are **19:30** and **19:15** respectively.
- Rolls stay on your device by default. In Backup & transfer, create an encrypted library file or enable automatic backups in the app’s HALF CAM folder on iCloud Drive. Keep the password and verify sync in Files before switching devices.
- **Deleting HALF CAM removes all film and photos stored inside the app.** Copies already exported to Photos are unaffected. Save the photos you want to keep first.

## Photo assignments and half-frame relay

Enable Photo assignments under Camera settings > Experimental features (off by default, per device). Choose a theme or a relay under Photo assignments when loading a roll. Free shooting is the default. Prompts appear after winding. Tap the counter to reread, pause or resume them. Pausing hides prompts while the sequence follows the frame count. A finished double exposure counts as one frame. Shoot solo or pass the same device back and forth. After six pairs, shoot freely. Tap the top plate in the viewer to revisit a photo’s prompt.

## MX double exposure

On a regular roll, wind the film and tap the **MX** key. Press the shutter twice on the same frame. Recompose or adjust exposure between shots without winding. Tap **MX 2/2** in the finder to toggle the first exposure overlay. It starts hidden, clears when you leave the app or finish the frame, and never affects the print. Tap the physical-style MX key again to keep just the first exposure. MX resets after this frame. Wind to advance and see the result after development.

## Free and membership

| Benefit | Free | Yearly | Lifetime |
|---|---|---|---|
| Rolls per month | 3 | 9 | Unlimited |
| Available frame counts | 12 | 12 / 24 / 36 | 12 / 24 / 36 / 54 / 72 |
| Monthly stereo prints | 2 | 30 | Unlimited |
| Travel, speed, motion borders and Live Photos | — | Yes | Yes |
| Monthly rush tickets | 1 | 3 | 6 |
| Payment | Free to use | Auto-renewing yearly subscription | One-time purchase |

Select a developed frame in the album and choose Wiggle 4. The first use downloads a depth model (about 46 MB) from Apple. Processing stays on device. Save a 4-second MP4, GIF or four-view strip. Members can also save Live Photos. Previews are free. The first successful save per frame uses one sheet. Repeat saves remain free across formats and months. The local print history and monthly allowance do not transfer with archives or library backups.

- Every tier retains the development wait. One rush ticket skips the wait for one roll.
- Monthly tickets expire at the start of the next month. Purchased tickets do not expire; their balance can sync when iCloud is enabled.
- Prices are shown in the in-app store. Restore purchases is supported.

## Spectral development

On iOS 27 or later, compatible ProRAW photos use Apple RAW 9 when available.

Development uses [SpektraLab](https://github.com/JamesQiu2005/SpektraLab), with film and paper spectral data from [spektrafilm](https://github.com/andreavolpato/spektrafilm).

The Swift bridge calls the engine through its C ABI. `SPEKTRA_ENGINE=1` is enabled in the project. Failed engine processing does not fall back to a LUT. See [`SPEKTRA.md`](SPEKTRA.md) for integration details.

## Development and building

### Requirements

- iOS 17 or iPadOS 17 or later. Standard phones use portrait. iPad supports rotation and the layout adapts to expanded screens.
- macOS and a full Xcode installation with the iOS 27.1 SDK or later to compile Mark II.
- The current engine script builds **arm64** libraries for devices and simulators. An Apple Silicon Mac is recommended for simulator development.
- Validate camera capture, lens switching, ProRAW, haptics and purchases on the appropriate hardware and test environments.

### Open the project

```sh
git clone https://github.com/xuyue1998/halfcam.git
cd halfcam
open HalfCam.xcodeproj
```

Select the `HalfCam` scheme and a destination. For device builds, use your own signing team for both the app and the `DevelopLive` extension. Configure Bundle IDs, iCloud and in-app purchases as needed.

[`HalfCam.storekit`](HalfCam.storekit) provides local StoreKit test data and can be selected in the scheme's Run options. It does not update App Store Connect.

### Rebuild the engine

If engine artifacts are missing or need rebuilding:

```sh
./scripts/fetch-spektralab.sh
./scripts/build-spektra-ios.sh
```

The script defaults to `/Applications/Xcode.app/Contents/Developer`. Set `DEVELOPER_DIR` if Xcode is installed elsewhere.

The current simulator library contains arm64 only. On an Apple Silicon Mac, explicitly select arm64 if a command-line build reports missing x86_64 symbols. Ensure `DEVELOPER_DIR` points to a full Xcode installation, not Command Line Tools:

```sh
xcodebuild \
  -project HalfCam.xcodeproj \
  -scheme HalfCam \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/HalfCamDerivedData \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO \
  build
```

### Mark II simulator tests

After the build above, run both checks with the iOS 17.5 simulator runtime installed. The processing script also requires Pillow. Each script creates and removes a separate simulator with its own photo and roll libraries.

```sh
APP=/tmp/HalfCamDerivedData/Build/Products/Debug-iphonesimulator/HalfCam.app
python3 scripts/check_mark_ii_simulator.py "$APP"
python3 scripts/check_mark_ii_simulator.py "$APP" --contact-only
python3 scripts/check_mark_ii_simulator.py "$APP" --album-only
python3 scripts/check_develop_simulator.py "$APP" --long-rolls
```

For in-place upgrades, run `python3 scripts/check_upgrade_simulator.py "$APP_110" "$APP"` with a 1.1.0 or 2.0.0 simulator build first. It checks roll states, photo hashes, exports, preferences and tickets.

The UI tests cover export before deletion, cleanup retries after relaunch, strict mode from frame zero, failed writes and retries, single-frame exports across spreads, returning from the tutorial and revoked camera access. With strict mode off, they check that cancelling an unload preserves the armed frame and confirming sends the exposed roll to the darkroom without refunding the load. Processing tests cover interruption and recovery with rolls of up to 72 frames.

### Copy checks

```sh
python3 scripts/check_copy.py
python3 scripts/check_copy.py --inventory
python3 -m doctest scripts/check_copy.py
python3 -m unittest discover -s scripts -p test_check_copy.py
```

See [`docs/COPY.md`](docs/COPY.md) for terminology and maintenance guidance. These checks do not replace Xcode builds or device testing.

### Code map

- `HalfCam/Camera/`: capture, finder, loading and mechanical controls.
- `HalfCam/Film/`: film catalog, image processing and the spectral-engine bridge.
- `HalfCam/Develop/`: darkroom, collection notifications and Live Activity management.
- `HalfCam/Album/`: darkbox, album, export and settings.
- `HalfCam/Store/`: StoreKit entitlements and membership UI.
- `HalfCam/Feel/` and `HalfCam/Theme/`: sound, haptics, materials and visual styling.
- `DevelopLive/`: Lock Screen and Dynamic Island extension.
- `vendor/`, `scripts/`, `docs/`: dependencies, tooling, website and project documentation.

## Licence

HALF CAM is released under [GNU GPL-3.0-or-later](LICENSE), without warranty.

- SpektraLab engine: GPL-3.0-or-later, Hanze Qiu / JamesQiu2005
- Film process model, measured profiles, print LUTs: CC BY-SA 4.0, Andrea Volpato / spektrafilm

See [`NOTICE.md`](NOTICE.md) and [`LICENSE-SPEKTRAFILM.txt`](LICENSE-SPEKTRAFILM.txt).

Corresponding source: <https://github.com/xuyue1998/halfcam>

## Legal

- [Legal notices](https://xuyue1998.github.io/halfcam/legal.html)
- [Privacy Policy](https://xuyue1998.github.io/halfcam/privacy.html)

HALF CAM is independent. Not affiliated with any film or camera brand. Store materials and this repository do not use third-party marks as selling points.
