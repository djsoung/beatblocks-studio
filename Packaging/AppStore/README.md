# BeatBlocks Studio Lite 的 Mac App Store 建置

先在完整的 Xcode 登入已加入 Apple Developer Program 的帳號。商店 App ID 為
`local.djsoung.beatblocks.lite`。下列指令會建置 Lite 1.0.7 的原生 Xcode Archive，
設定 App Sandbox，內附繼承 Sandbox 的 MP3 編碼器及四聲部 STEM 引擎。
引擎與 UMX-HQ 模型都在 App 內，執行時可離線分軌。

```bash
BEATBLOCKS_APP_STORE_TEAM_ID=YOUR_TEAM_ID ./Packaging/build-app-store.sh archive
```

可用 `BEATBLOCKS_APP_STORE_VERSION` 和 `BEATBLOCKS_APP_STORE_BUILD_NUMBER` 指定商店版本及建置編號，預設為 1.0.7 和 36。成品位於
`build/AppStore`。Xcode Organizer 可用同一份 Archive 執行 App Store Connect 的驗證、
簽署及上傳。腳本也會產生供 `xcodebuild -exportArchive` 匯出使用的
`ExportOptions.plist`，並保留指定的版本與建置編號。

省略 Team ID 時，會使用本機臨時簽章，供 Sandbox 驗證。此簽章需要透過 Xcode 的
App Store 發行流程重新簽署，才能交付給 Apple。若只需要建立 Xcode 專案，可把
`archive` 改成 `prepare`。
