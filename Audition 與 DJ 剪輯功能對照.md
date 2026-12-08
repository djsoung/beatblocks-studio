# BeatBlocks Studio 的 Audition 與 DJ 工作流對照

## Audition 的多軌剪歌流程

| 工作 | BeatBlocks Studio v0.9.2 | Adobe 參考 |
| --- | --- | --- |
| 專案儲存 | 首次儲存及另存可自訂名稱與位置，建立 Backup、Conformed Files、Imported Files、Merged Files。整個專案資料夾可搬移。 | |
| 多軌編排 | 可切換單曲波形與多軌工作區。V、R、Q、B 分別切換指標、切刀、拉伸和框選，E 顯示可編輯的音量線。拖曳預覽會顯示波形和拍格。可建立跨軌群組。 | [多軌編排與剪輯](https://helpx.adobe.com/audition/desktop/mixing-multitrack-sessions/arranging-editing-multitrack-clips.html) |
| 裁切與拉伸 | 拉兩側可延伸來源，切到碼錶工具後拉兩側可變速。也可將開頭或結尾裁到播放頭，以 50% 至 200% 變速並選擇是否鎖定音高。 | [多軌拉伸](https://helpx.adobe.com/audition/desktop/mixing-multitrack-sessions/multitrack-clip-stretching.html) |
| 接歌與淡化 | 選兩段後可從右鍵套用交錯淡出淡入。相接的片段可借用裁切點外的原音交接，兩段起訖維持原位。有留白時可各自淡出、淡入。 | [多軌淡化與交叉淡化](https://helpx.adobe.com/audition/desktop/mixing-multitrack-sessions/clip-volume-matching-fading-mixing.html) |
| 標記與混音 | 支援原曲和 Session 標記、每 16 拍虛線、方塊 dB 增益與音量控制點、每軌靜音與 Solo、各軌及主輸出電平。混音匯出可選格式、範圍、聲道及標記。 | [標記](https://helpx.adobe.com/audition/desktop/editing-audio-files/clip-markers-for-multitrack-in-audition.html) · [音軌控制](https://helpx.adobe.com/audition/desktop/mixing-multitrack-sessions/basic-multitrack-controls.html) |
| 改編歌長 | 依原曲拍格提出段落，保留指定八拍，例如 1＋4。校正第一拍後可重算段落，既有編排維持原位。Audition Remix 可自動搜尋剪接點，以接近指定總長。 | [Audition Remix](https://helpx.adobe.com/audition/desktop/mixing-multitrack-sessions/creating-remix.html) |

適合延伸的編排功能有時間範圍選取、選擇作用音軌的波紋刪除、淡化曲線選擇與音量關鍵影格。一般刪除可保留空拍，波紋刪除適合使用者明確要收掉留白的情況。 [時間選取與波紋刪除](https://helpx.adobe.com/audition/desktop/mixing-multitrack-sessions/arranging-editing-multitrack-clips.html) · [音量包絡](https://helpx.adobe.com/audition/desktop/mixing-multitrack-sessions/automating-mixes-envelopes1.html)

## 拍格與跨歌同步

可直接輸入 BPM、跟拍點按 BPM，並用原曲秒數、播放頭或每次 10 毫秒微調第一拍。「重新分析段落」更新建議，「重新分析並切割」更新時間軸上的整首歌或完整自動段落。框選兩首歌後可以選基準片段，只同步速度，或將另一段第一個可用的強拍移到相同位置。 [Serato Sync](https://support.serato.com/hc/en-us/articles/203056994-SYNC-with-Serato-DJ)

單曲的拍格校正與 DJ 控制可同時橫向展開。藍色量化虛線可依 4、8、16 或 32 拍顯示，並調整線條粗細。

## 四聲部與 Main Out 效果

- **人聲、旋律／伴奏、Bass、鼓**。在這台 Mac 的 djay Pro 確認 Neural Mix 已顯示四聲部的 Solo、Mute 和音量。BeatBlocks Studio 使用本機 Stemd 對原音先分離，再依每個方塊獨立開關。已在 v0.6 視窗用 18 秒歌曲測試分離和關閉人聲。旋律聲部含其餘伴奏，分離結果會受歌曲混音影響。 [djay Stems](https://help.algoriddim.com/user-manual/djay-pro-mac/performance-tools/stems) · [Serato Stems](https://support.serato.com/hc/en-us/articles/5700921209615-Using-Stems) · [Stemd API](https://github.com/nsaintot/stemd/blob/v0.3.0/docs/api.md) · [模型文件](https://github.com/nsaintot/stemd/blob/v0.3.0/docs/models.md)
- **Echo Out／Reverb Out／Vinyl Brake**。片尾效果可用選單或前後箭頭切換。ON／OFF 獨立控制，拍數可選 1 拍、1/2、1/4、1/8，D/W 控制效果強度。Vinyl Brake 於片段最後一段逐漸降速、降調並於片段結尾煞停。效果路由可設定鼓聲、Bass、旋律和人聲。 [djay 效果面板](https://help.algoriddim.com/user-manual/djay-pro-mac/performance-tools/effects/effects-section)
- **DJ 音軌與單曲控制**。多軌左側可切換到 DJ 混音控制，可輸入 BPM、同步兩軌所選片段、調整三頻 EQ、濾波與音量。單曲 DJ 可調整試聽速度、音高鎖定、EQ、濾波及音量，並用原音切換比較。兩個工作區都可獨立將 EQ 歸零。
- **單軌 FX**。音量下方有一個效果欄位，支援 Audio Unit 和 VST3 音訊效果的公開參數與旁通。預聽和匯出會先處理該音軌，再送往 Main Out。VST3 使用 Steinberg 的 MIT SDK 介面。 [Steinberg VST3 宿主文件](https://steinbergmedia.github.io/vst3_dev_portal/pages/FAQ/Hosting.html) · [SDK 授權](https://github.com/steinbergmedia/vst3sdk/blob/v3.8.0_build_66/LICENSE.txt)
- **Main Out**。本機 djay Pro 的混音器主輸出選單列出系統 Audio Units。BeatBlocks Studio 可在 Main Out 選一個已安裝的 AU，套用到多軌預聽及匯出。已用 Apple AUNBandEQ 驗證，第三方 AU 的相容性待逐一試聽。此版的外掛入口採 AU。 [djay Main Out](https://help.algoriddim.com/user-manual/djay-pro-mac/performance-tools/effects/main-out-effects) · [Apple Audio Unit 宿主](https://developer.apple.com/documentation/audiotoolbox/incorporating-audio-effects-and-instruments) · [VST3 宿主](https://steinbergmedia.github.io/vst3_dev_portal/pages/FAQ/Hosting.html)
