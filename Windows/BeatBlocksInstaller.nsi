Unicode true
RequestExecutionLevel user
SetCompressor zlib
CRCCheck on

!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "WinVer.nsh"
!include "x64.nsh"
!include "FileFunc.nsh"
!include "package.nsh"

!define VC_RUNTIME_KEY "Software\Microsoft\VisualStudio\14.0\VC\Runtimes\${ARCH}"

Name "${PRODUCT}"
OutFile "${ARTIFACT}"
InstallDir "$LOCALAPPDATA\Programs\${PRODUCT}"
InstallDirRegKey HKCU "${UNINSTALL_KEY}" "InstallLocation"
BrandingText "DJ Soung  ·  BeatBlocks Studio"
ShowInstDetails show
ShowUninstDetails show
VIProductVersion "${VERSION}.0"
VIAddVersionKey /LANG=1028 "ProductName" "${PRODUCT}"
!ifdef LITE_EDITION
    VIAddVersionKey /LANG=1028 "FileDescription" "BeatBlocks Studio Lite Windows 安裝程式"
!else
    VIAddVersionKey /LANG=1028 "FileDescription" "BeatBlocks Studio Windows 預覽版安裝程式"
!endif
VIAddVersionKey /LANG=1028 "FileVersion" "${VERSION}.0"
VIAddVersionKey /LANG=1028 "ProductVersion" "${VERSION}"
VIAddVersionKey /LANG=1028 "CompanyName" "DJ Soung"
VIAddVersionKey /LANG=1028 "LegalCopyright" "DJ Soung"

!define MUI_ABORTWARNING
!define MUI_ICON "BeatBlocks.ico"
!define MUI_UNICON "BeatBlocks.ico"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "TradChinese"

Function .onInit
    SetShellVarContext current
    ${IfNot} ${AtLeastWin11}
        MessageBox MB_ICONSTOP|MB_OK "這個安裝包需要 Windows 11。"
        SetErrorLevel 2
        Abort
    ${EndIf}
    !if "${ARCH}" == "ARM64"
        ${IfNot} ${IsNativeARM64}
            MessageBox MB_ICONSTOP|MB_OK "這是 ARM64 安裝包。Intel 或 AMD 電腦請下載 x64 安裝包。"
            SetErrorLevel 2
            Abort
        ${EndIf}
    !else
        ${IfNot} ${IsNativeAMD64}
        ${AndIfNot} ${IsNativeARM64}
            MessageBox MB_ICONSTOP|MB_OK "這個安裝包需要 x64 或 ARM64 電腦。"
            SetErrorLevel 2
            Abort
        ${EndIf}
    !endif
    !ifdef REQUIRE_VC_RUNTIME
        Call RequireVCRuntime
    !endif
FunctionEnd

!ifdef REQUIRE_VC_RUNTIME
Function RequireVCRuntime
    SetRegView 64
    ReadRegDWORD $0 HKLM "${VC_RUNTIME_KEY}" "Installed"
    ReadRegDWORD $1 HKLM "${VC_RUNTIME_KEY}" "Minor"
    SetRegView 32
    ${If} $0 == 1
    ${AndIf} $1 >= 44
        Return
    ${EndIf}
    ReadRegDWORD $0 HKLM "${VC_RUNTIME_KEY}" "Installed"
    ReadRegDWORD $1 HKLM "${VC_RUNTIME_KEY}" "Minor"
    ${If} $0 == 1
    ${AndIf} $1 >= 44
        Return
    ${EndIf}
    ${IfNot} ${Silent}
        MessageBox MB_ICONINFORMATION|MB_YESNO|MB_DEFBUTTON2 "Stem 需要 Microsoft Visual C++ 14.44 或更新版本。要開啟 Microsoft 官方下載嗎？安裝完成後請再執行 BeatBlocks 安裝程式。" IDNO prereq_missing
        ExecShell "open" "${VC_DOWNLOAD}"
    ${EndIf}
    prereq_missing:
    SetErrorLevel 3
    Abort
FunctionEnd
!endif

Section "BeatBlocks Studio" Main
    SetOverwrite on
    !ifdef LITE_EDITION
        ReadRegStr $0 HKCU "${UNINSTALL_KEY}" "InstallLocation"
        ${If} $0 == $INSTDIR
            !include "remove-legacy-lite.nsh"
        ${EndIf}
    !endif
    !include "install-files.nsh"
    SetOutPath "$INSTDIR"
    WriteUninstaller "$INSTDIR\Uninstall.exe"
    CreateDirectory "$SMPROGRAMS\${PRODUCT}"
    CreateShortCut "$SMPROGRAMS\${PRODUCT}\${PRODUCT}.lnk" "$INSTDIR\${APP_EXE}"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "${PRODUCT}"
    !ifdef LITE_EDITION
        WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
    !else
        WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION} preview"
    !endif
    WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\${APP_EXE},0"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "Publisher" "DJ Soung"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '$\"$INSTDIR\Uninstall.exe$\"'
    WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
    WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
    ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
    WriteRegDWORD HKCU "${UNINSTALL_KEY}" "EstimatedSize" $0
SectionEnd

Section "Uninstall"
    SetShellVarContext current
    !include "uninstall-files.nsh"
    Delete "$INSTDIR\Uninstall.exe"
    RMDir "$INSTDIR"
    Delete "$SMPROGRAMS\${PRODUCT}\${PRODUCT}.lnk"
    RMDir "$SMPROGRAMS\${PRODUCT}"
    DeleteRegKey HKCU "${UNINSTALL_KEY}"
SectionEnd
