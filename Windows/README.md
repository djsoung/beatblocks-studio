# BeatBlocks Studio for Windows · PRO／Lite 0.1.1 預覽版

製作人 DJ Soung

## 開啟

解壓縮整個 ZIP 後，執行 BeatBlocks PRO.exe 或 BeatBlocks Lite.exe。一般 Intel／AMD 的 64 位元 Windows 電腦用 x64，Windows on Arm 電腦用 ARM64。此為免安裝預覽版，EXE 尚未取得 Windows 程式碼簽章。

## 剪輯

- 匯入或拖入本機音檔。按「單曲」看原音波形，按「多軌」剪輯及混音。
- R 切刀、V 指標、S 磁鐵。切刀移上波形先看切線，點擊才切開。磁鐵能吸附到其他音軌的片段邊緣。暫時按住 Alt 可自由移動剪切位置。
- 指標拖片段本身移動。拖下側兩端可裁切，拖上側兩角可調淡入淡出。右側也能輸入數值。
- 選片段可以調整歌曲 BPM 及第一拍、音量、淡化和速度。速度採變速變調。開啟「拍格」後顯示拍線。
- 空白鍵播放／暫停，L 切換循環。滾輪以滑鼠位置縮放，Shift＋滾輪換音軌，Ctrl＋滾輪左右平移。
- Ctrl＋Z 復原，Ctrl＋Y 重做。可複製片段並貼到播放頭，也可刪除選取的片段。
- 「輸出 WAV」匯出多軌混音。音檔解碼由 Windows 的 Media Foundation 提供。

## Session

首次儲存或另存會建立一個專案資料夾，內含 .beatblocks、Conformed Files、Backup 和 Merged Files。搬移 Session 時，請移動整個資料夾。從 macOS 搬過來時也請先選擇攜帶媒體。外掛和音效設定可保存在資料中，目前 Windows 預覽版以可支援的剪輯與混音功能播放。

## PRO 的 Main Out 調音

在多軌右欄選擇「Main Out 調音」。可設定立體聲寬度、壓縮閾值與比例、峰值上限、低頻與高頻 EQ，以及總輸出音量。輸入後按「套用」，並用「啟用調音」和「旁通」切換。這些設定寫入 Session，啟用時會作用於多軌播放與 WAV 匯出。

Lite 保留共享的多軌剪輯、混音與 WAV 匯出。讀取含 Windows PRO 調音的 Session 時，Lite 保留其設定，並依 Lite 可處理的內容混音。Windows 和 macOS 的調音參數分開保存。

這份原始碼的 Windows 0.1.1 版可開啟 .beatblocks 專案。如需搬移 .sesx，請先在 Mac 將它匯入並另存為攜帶媒體的 BeatBlocks 專案。新版安裝檔的功能與格式支援請參考各版的發行說明。

## 從原始碼建置

Windows 上以 CMake 3.20 以上及支援 C++17 的工具鏈建置。可以在設定階段指定 BEATBLOCKS_JSON_INCLUDE，以使用既有的 nlohmann/json 3.12.0 單檔標頭。免安裝版本在 Windows 10／11 執行時使用 Windows 原有的音訊元件。

```powershell
cmake -S Windows -B build-win -A x64
cmake --build build-win --config Release
ctest --test-dir build-win -C Release --output-on-failure
```

建置會產生 PRO 和 Lite 的 EXE。ARM64 版可將設定命令的 `-A x64` 改成 `-A ARM64`。
