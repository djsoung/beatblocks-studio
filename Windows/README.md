# BeatBlocks Studio for Windows · PRO 0.1.2／Lite 0.1.4

製作人 DJ Soung

## 安裝與開啟

在 GitHub Releases 的 Windows 區選擇 PRO 或 Lite，再下載 x64 或 ARM64 安裝檔。Intel／AMD 電腦選 x64，Windows on Arm 電腦選 ARM64。安裝後從「開始」開啟 BeatBlocks Studio。安裝檔尚未取得 Windows 程式碼簽章。

PRO 安裝包內附四聲部分離模型、ONNX Runtime、VST3 處理程式和 mda 效果。若電腦還沒有 Microsoft Visual C++ 14.44 以上的執行元件，PRO 安裝程式會提供對應架構的 Microsoft 官方下載。第三方 VST3 請另外安裝。Lite 以單曲與多軌剪輯為主，可直接安裝。

## 單曲與多軌剪輯

- 匯入或拖入本機音檔。按「單曲」看整首波形，按「多軌」剪輯及混音。
- R 切刀、V 指標、S 磁鐵。切刀移上波形先看切線，點擊才切開。磁鐵吸附片段邊緣，按住 Alt 可暫時取消吸附。
- 指標拖片段本身移動。拖下側兩端裁切，拖上側兩角調淡入淡出。右側可輸入 BPM、第一拍、音量、淡化及速度。
- 開啟「拍格」後顯示拍線。選取方塊、移動播放指針，再按「設定拍格起點」可調整這個方塊的第一拍。空白鍵播放／暫停，L 切換循環。滾輪以滑鼠位置縮放，Shift＋滾輪換音軌，Ctrl＋滾輪左右平移。
- Ctrl＋Z 復原，Ctrl＋Y 重做。可複製片段並貼到播放頭，也可刪除選取的片段。
- 「輸出 WAV」在單曲模式匯出所選歌曲，在多軌模式匯出總混音。播放和 WAV 會套用相同的效果設定。

## 持續效果

- Lite 點右側「持續效果」，PRO 點「片段效果」。可選 Echo、Reverb、濾波、Chorus、Gate、Overdrive 等 16 種內建效果，再調整效果拍數、強度和乾／濕比例。勾選「啟用持續效果」後按「套用」。
- 「單曲」套用到整首，「多軌」套用到所選片段。PRO 可另外選擇效果要處理的 Stem 聲部和片尾效果。

## PRO 的 Stem 與 VST3

- 點右側「Stem」，勾選鼓聲、Bass、旋律、人聲，再按「套用所選聲部」。單曲模式作用於整首，多軌模式可單獨設定所選片段。按「還原原音」可切回原曲。
- Windows 版使用 Open-Unmix UMX-HQ 和 ONNX Runtime 在本機 CPU 分離。音訊留在電腦上。Windows 與 Mac 使用不同的分離模型。
- 點右側「VST3」選擇內附效果，或載入已安裝的外掛。可調整外掛公開的參數、旁通或移除。外掛在獨立處理程式執行。已驗證內附 mda 效果，其他外掛的支援視 Windows 版本及架構而定。

## PRO 工作區

- **編曲**可從「製作 → 編曲與取樣 Pad」進入。用 `1234`、`QWER`、`ASDF`、`ZXCV` 觸發對應的 16 個 Pad。建立場景、編輯步進、安排重複次數、試聽，並將編曲送到多軌播放頭。Windows 同步變速時，音高會隨速度變化。
- **Serato 歌單**可從「製作 → Serato 歌單」進入。支援新版 SQLite 和舊版 `.crate`，可搜尋、顯示歌單 BPM、試播本機歌曲前 30 秒，並匯入軟體。讀取時不會修改原歌單。
- **片尾效果**可從右側「片段效果」設定。可選 Echo Out、Reverb Out、Vinyl Brake，有獨立開關、拍數和 Stem 路由。
- **Main Out 調音**處理多軌混音後的總輸出。可設定立體聲寬度、壓縮閾值、比例、峰值上限、低頻和高頻 EQ，以及總輸出音量。

## Session 與平台差異

儲存或另存會建立專案資料夾，內含 `.beatblocks`、Conformed Files、Backup 和 Merged Files。請搬移整份資料夾，以保留來源音檔和已分離的 Stem。Lite 會保留從 PRO 讀到的設定與分軌檔案。剪輯、預聽與 WAV 匯出會使用原始音檔和 Lite 支援的混音設定。Mac 的 Audition `.sesx` 轉檔可先轉成攜帶媒體的 BeatBlocks Session，再移到 Windows 開啟。

## 從原始碼建置

使用 CMake 3.20 以上與支援 C++17 的工具鏈。`BEATBLOCKS_JSON_INCLUDE` 可指定 nlohmann/json 3.12.0 標頭位置，`BEATBLOCKS_ONNX_RUNTIME_INCLUDE` 可指定 ONNX Runtime 1.24.4 標頭位置。

```powershell
cmake -S Windows -B build-win -A x64
cmake --build build-win --config Release
ctest --test-dir build-win -C Release --output-on-failure
```

使用 Visual Studio 建置 ARM64 版時，將 `-A x64` 改成 `-A ARM64`。建置會產生 PRO、Lite、VST3 處理程式和音訊測試。`package_windows.py --edition Lite` 可單獨打包 Lite。PRO 套件另含與目標架構相符的 VST3、分離引擎與授權文件。
