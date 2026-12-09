"""Generate the native App Store Xcode project from the current Swift sources."""

import json
import plistlib
import sys
from pathlib import Path
from xml.sax.saxutils import escape


ROOT = Path(__file__).resolve().parents[2]
CONFIG = Path(__file__).resolve().parent
PRODUCT = "BeatBlocks Studio Lite"
SCHEME = "BeatBlocksStore"


class Project:
    """Write the small subset of OpenStep property lists used by an Xcode project."""

    def __init__(self):
        self.objects = {}

    def add(self, kind, **attrs):
        identifier = f"{len(self.objects) + 1:024X}"
        self.objects[identifier] = dict(isa=kind, **attrs)
        return identifier

    def file(self, path, kind):
        return self.add("PBXFileReference", lastKnownFileType=kind, name=path.name,
                        path=str(path), sourceTree="<absolute>")

    def build_file(self, reference, **attrs):
        return self.add("PBXBuildFile", fileRef=reference, **attrs)

    def group(self, name, children):
        return self.add("PBXGroup", name=name, children=children, sourceTree="<group>")

    def configuration(self, settings):
        release = self.add("XCBuildConfiguration", buildSettings=settings, name="Release")
        return self.add("XCConfigurationList", buildConfigurations=[release],
                        defaultConfigurationName="Release", defaultConfigurationIsVisible=0)

    def serialize(self, root_object):
        return "// !$*UTF8*$!\n" + self.value({
            "archiveVersion": 1, "classes": {}, "objectVersion": 56,
            "objects": self.objects, "rootObject": root_object,
        })

    @staticmethod
    def value(obj, depth=0):
        indent = "\t" * depth
        if isinstance(obj, dict):
            lines = [f"{indent}\t{Project.value(key)} = {Project.value(value, depth + 1)};"
                     for key, value in obj.items()]
            return "{\n" + "\n".join(lines) + "\n" + indent + "}"
        if isinstance(obj, list):
            return "(" + ", ".join(Project.value(value, depth) for value in obj) + ")"
        return json.dumps(obj, ensure_ascii=False)


def app_info():
    identifier = "local.djsoung.beatblocks.session"
    audition = "local.djsoung.beatblocks.audition-session"
    return {
        "CFBundleDevelopmentRegion": "zh-Hant-TW",
        "CFBundleDisplayName": PRODUCT,
        "CFBundleExecutable": "$(EXECUTABLE_NAME)",
        "CFBundleIconFile": "AppIcon",
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": PRODUCT,
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "$(MARKETING_VERSION)",
        "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
        "ITSAppUsesNonExemptEncryption": False,
        "LSApplicationCategoryType": "public.app-category.music",
        "LSMinimumSystemVersion": "$(MACOSX_DEPLOYMENT_TARGET)",
        "NSHighResolutionCapable": True,
        "CFBundleDocumentTypes": [
            {"CFBundleTypeName": "BeatBlocks Studio Session", "CFBundleTypeRole": "Editor",
             "LSHandlerRank": "Alternate", "LSItemContentTypes": [identifier]},
            {"CFBundleTypeName": "Adobe Audition Session", "CFBundleTypeRole": "Viewer",
             "LSHandlerRank": "Alternate", "LSItemContentTypes": [audition]},
            {"CFBundleTypeName": "Audio File", "CFBundleTypeRole": "Viewer",
             "LSHandlerRank": "Alternate", "LSItemContentTypes": [
                 "com.microsoft.waveform-audio", "public.mp3", "public.aiff-audio",
                 "com.apple.m4a-audio", "public.aac-audio", "org.xiph.flac",
                 "com.apple.coreaudio-format",
             ]},
        ],
        "UTExportedTypeDeclarations": [
            {"UTTypeIdentifier": identifier, "UTTypeDescription": "BeatBlocks Studio Session",
             "UTTypeConformsTo": ["public.json"],
             "UTTypeTagSpecification": {"public.filename-extension": ["beatblocks"]}},
        ],
        "UTImportedTypeDeclarations": [
            {"UTTypeIdentifier": audition, "UTTypeDescription": "Adobe Audition Session",
             "UTTypeConformsTo": ["public.xml"],
             "UTTypeTagSpecification": {"public.filename-extension": ["sesx"]}},
        ],
    }


def make_project(work, bundle_id, version, build_number, team):
    inputs = work / "Inputs"
    (inputs / "Info.plist").write_bytes(plistlib.dumps(app_info()))
    project = Project()
    sources = [project.file(path, "sourcecode.swift") for path in sorted((ROOT / "Sources").glob("*.swift"))]
    app = project.add("PBXFileReference", explicitFileType="wrapper.application",
                      path=f"{PRODUCT}.app", sourceTree="BUILT_PRODUCTS_DIR")
    helpers = [
        project.file(inputs / name, "compiled.mach-o.executable")
        for name in ("lame", "BeatBlocksStem")
    ]
    runtime = project.file(inputs / "libonnxruntime.1.24.4.dylib", "compiled.mach-o.dylib")
    products = project.group("Products", [app])
    languages = [
        project.add("PBXFileReference", lastKnownFileType="text.plist.strings", name=language,
                    path=str(ROOT / "Resources" / f"{language}.lproj" / "Localizable.strings"),
                    sourceTree="<absolute>")
        for language in ("zh-Hant-TW", "en")
    ]
    strings = project.add("PBXVariantGroup", name="Localizable.strings", children=languages, sourceTree="<group>")
    resources = [
        project.file(ROOT / "Resources" / "AppIcon.icns", "image.icns"),
        project.file(ROOT / "Resources" / "dj-soung-logo.png", "image.png"),
        project.file(CONFIG / "PrivacyInfo.xcprivacy", "text.xml"),
        project.file(inputs / "BeatBlocks-LICENSE.txt", "text"),
        project.file(inputs / "ThirdParty", "folder"),
        project.file(inputs / "StemModels", "folder"),
        strings,
    ]
    main = project.group("BeatBlocks", [
        project.group("Sources", sources), project.group("Resources", resources),
        project.group("Signing", [
            project.file(CONFIG / "BeatBlocks.entitlements", "text.plist.entitlements"),
            project.file(CONFIG / "Helpers.entitlements", "text.plist.entitlements"),
        ]),
        *helpers, runtime, products,
    ])
    phases = [
        project.add("PBXSourcesBuildPhase", buildActionMask=2147483647,
                    files=[project.build_file(source) for source in sources],
                    runOnlyForDeploymentPostprocessing=0),
        project.add("PBXFrameworksBuildPhase", buildActionMask=2147483647,
                    files=[], runOnlyForDeploymentPostprocessing=0),
        project.add("PBXResourcesBuildPhase", buildActionMask=2147483647,
                    files=[project.build_file(resource) for resource in resources],
                    runOnlyForDeploymentPostprocessing=0),
        project.add("PBXCopyFilesBuildPhase", buildActionMask=2147483647,
                    dstPath="", dstSubfolderSpec=6, files=[
                        project.build_file(helper, settings={"ATTRIBUTES": ["CodeSignOnCopy"]})
                        for helper in helpers
                    ], name="Embed Helpers", runOnlyForDeploymentPostprocessing=0),
        project.add("PBXCopyFilesBuildPhase", buildActionMask=2147483647,
                    dstPath="", dstSubfolderSpec=10, files=[
                        project.build_file(runtime, settings={"ATTRIBUTES": ["CodeSignOnCopy"]})
                    ], name="Embed ONNX Runtime", runOnlyForDeploymentPostprocessing=0),
    ]
    settings = {
        "ALWAYS_SEARCH_USER_PATHS": "NO",
        "ARCHS": "arm64",
        "CODE_SIGN_ENTITLEMENTS": str(CONFIG / "BeatBlocks.entitlements"),
        "CODE_SIGN_STYLE": "Automatic",
        "COPY_PHASE_STRIP": "NO",
        "CURRENT_PROJECT_VERSION": build_number,
        "DEAD_CODE_STRIPPING": "YES",
        "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
        "ENABLE_HARDENED_RUNTIME": "YES" if team else "NO",
        "EXECUTABLE_NAME": "BeatBlocks",
        "GENERATE_INFOPLIST_FILE": "NO",
        "INFOPLIST_FILE": str(inputs / "Info.plist"),
        "MARKETING_VERSION": version,
        "PRODUCT_BUNDLE_IDENTIFIER": bundle_id,
        "PRODUCT_MODULE_NAME": "BeatBlocks",
        "PRODUCT_NAME": PRODUCT,
        "SKIP_INSTALL": "NO",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "BEATBLOCKS_LITE BEATBLOCKS_MAC_APP_STORE",
        "SWIFT_COMPILATION_MODE": "wholemodule",
        "SWIFT_OPTIMIZATION_LEVEL": "-Osize",
        "SWIFT_VERSION": "5.0",
    }
    if team:
        settings["DEVELOPMENT_TEAM"] = team
    else:
        settings["CODE_SIGN_IDENTITY"] = "-"
        settings["CODE_SIGN_INJECT_BASE_ENTITLEMENTS"] = "NO"
    target = project.add("PBXNativeTarget", buildConfigurationList=project.configuration(settings),
                         buildPhases=phases, buildRules=[], dependencies=[], name=SCHEME,
                         productName=PRODUCT, productReference=app,
                         productType="com.apple.product-type.application")
    root_object = project.add("PBXProject",
                             attributes={"LastUpgradeCheck": "2630", "TargetAttributes": {
                                 target: {"SystemCapabilities": {"com.apple.Sandbox": {"enabled": 1}}}
                             }},
                             buildConfigurationList=project.configuration({
                                 "MACOSX_DEPLOYMENT_TARGET": "14.0",
                                 "SDKROOT": "macosx",
                                 "SUPPORTED_PLATFORMS": "macosx",
                             }), compatibilityVersion="Xcode 14.0", developmentRegion="zh-Hant-TW",
                             hasScannedForEncodings=0, knownRegions=["zh-Hant-TW", "en", "Base"],
                             mainGroup=main, productRefGroup=products, projectDirPath="",
                             projectRoot="", targets=[target])
    project_dir = work / f"{SCHEME}.xcodeproj"
    schemes = project_dir / "xcshareddata" / "xcschemes"
    schemes.mkdir(parents=True, exist_ok=True)
    (project_dir / "project.pbxproj").write_text(project.serialize(root_object), encoding="utf-8")
    (schemes / f"{SCHEME}.xcscheme").write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2630" version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries>
      <BuildActionEntry buildForTesting="NO" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
        <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="{escape(PRODUCT)}.app" BlueprintName="{SCHEME}" ReferencedContainer="container:{SCHEME}.xcodeproj"/>
      </BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
''', encoding="utf-8")

    if team:
        (work / "ExportOptions.plist").write_bytes(plistlib.dumps({
            "destination": "export", "manageAppVersionAndBuildNumber": False,
            "method": "app-store-connect", "signingStyle": "automatic", "teamID": team,
        }))


if __name__ == "__main__":
    output, bundle_id, version, build_number, team = sys.argv[1:]
    make_project(Path(output).resolve(), bundle_id, version, build_number, team)
