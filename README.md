# Punk Music

优雅的 Mac 本地音乐播放器：⌘K 搜歌 → 试听 → 下载进私藏 → 封面墙 + 歌词播放。

![macOS](https://img.shields.io/badge/macOS-13.0+-black) ![Swift](https://img.shields.io/badge/SwiftUI-5.9-orange)

## 功能

- **私藏墙**：本地曲库封面墙，内嵌元数据与封面自动读取
- **⌘K 搜索**：yt-dlp 搜索 → 行内试听 → 一键下载（自动嵌标签、封面）
- **发现页**：Billboard Hot 100 / Spotify 全球榜 / Deezer 全球榜，榜单行内直接试听
- **歌词**：在线匹配 + 本地缓存，播放页歌词舞台
- **菜单栏歌词**：状态栏实时歌词卡拉OK填色，悬停变播放控制
- **系统集成**：控制中心「正在播放」、媒体键
- **曲库位置**：本机 / iCloud 云盘（多设备同步）/ 自定义文件夹，设置里一键切换
- **AI 归类**：新歌进库和点「整理」时，把没进歌单的歌（歌名、歌手、歌词片段）交给本机 Claude CLI 归进歌单，已归好的不动；没装 Claude CLI 时不生效
- **看视频**：详情页可切到这首歌的 YouTube 视频，上一首 / 下一首和自动连播都跟着切；看过的视频存一份 720p 在本机缓存（上限 5GB）

## 安装

从 [Releases](../../releases) 下载 DMG，拖进「应用程序」即可——[yt-dlp](https://github.com/yt-dlp/yt-dlp) 与 ffmpeg 已内置，零依赖。

## 从源码构建

```bash
brew install xcodegen
scripts/fetch-vendor.sh   # 拉取内置的 yt-dlp + ffmpeg（universal 二进制，不进 git）
xcodegen generate
xcodebuild -project PunkMusic.xcodeproj -scheme PunkMusic -configuration Release build
```

## 说明

个人项目，下载功能请仅用于个人学习与欣赏，尊重音乐人版权。
