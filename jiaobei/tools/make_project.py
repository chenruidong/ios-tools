#!/usr/bin/env python3
"""Generate Jiaobei.xcodeproj (iOS/iPadOS app + unit tests) using only standard Python.

Signing team and bundle ID prefix are inherited from ../Config.xcconfig (which optionally
includes gitignored ../local.xcconfig) so no personal identifiers are committed.
"""
from pathlib import Path
import hashlib

ROOT = Path(__file__).resolve().parent.parent
PROJECT = ROOT / "Jiaobei.xcodeproj"
PROJECT.mkdir(exist_ok=True)


def uid(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()[:24].upper()


objects = []


def add(name: str, value: str) -> None:
    objects.append(f"{uid(name)} = {{ {value} }};")


app_files = sorted((ROOT / "App").rglob("*.swift"))
sound_files = sorted((ROOT / "App" / "Sounds").glob("*"))
test_files = sorted((ROOT / "Tests").rglob("*.swift"))

for f in app_files:
    rel = str(f.relative_to(ROOT))
    add(rel, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{rel}"; sourceTree = "<group>";')
    add(rel + ":app-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")

for f in sound_files:
    rel = str(f.relative_to(ROOT))
    ftype = "audio.wav" if f.suffix == ".wav" else "file"
    add(rel, f'isa = PBXFileReference; lastKnownFileType = {ftype}; path = "{rel}"; sourceTree = "<group>";')
    add(rel + ":sound-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")

for f in test_files:
    rel = str(f.relative_to(ROOT))
    add(rel, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{rel}"; sourceTree = "<group>";')
    add(rel + ":test-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")

add("config-xcconfig", 'isa = PBXFileReference; lastKnownFileType = text.xcconfig; name = Config.xcconfig; path = "../Config.xcconfig"; sourceTree = "<group>";')
add("assets", 'isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = "App/Assets.xcassets"; sourceTree = "<group>";')
add("assets-build", f'isa = PBXBuildFile; fileRef = {uid("assets")};')
add("info-plist", 'isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = "App/Info.plist"; sourceTree = "<group>";')

add("product-app", 'isa = PBXFileReference; explicitFileType = wrapper.application; path = "Jiaobei.app"; sourceTree = BUILT_PRODUCTS_DIR;')
add("product-tests", 'isa = PBXFileReference; explicitFileType = wrapper.cfbundle; path = "JiaobeiTests.xctest"; sourceTree = BUILT_PRODUCTS_DIR;')

add("group-sounds", "isa = PBXGroup; children = (" + ",".join(uid(str(f.relative_to(ROOT))) for f in sound_files) + '); name = Sounds; sourceTree = "<group>";')
add(
    "group-app",
    "isa = PBXGroup; children = ("
    + ",".join(uid(str(f.relative_to(ROOT))) for f in app_files)
    + f',{uid("assets")},{uid("group-sounds")},{uid("info-plist")}); name = App; sourceTree = "<group>";',
)
add("group-tests", "isa = PBXGroup; children = (" + ",".join(uid(str(f.relative_to(ROOT))) for f in test_files) + '); name = Tests; sourceTree = "<group>";')
add("group-products", f'isa = PBXGroup; children = ({uid("product-app")},{uid("product-tests")}); name = Products; sourceTree = "<group>";')
add("group-main", f'isa = PBXGroup; children = ({uid("config-xcconfig")},{uid("group-app")},{uid("group-tests")},{uid("group-products")}); name = ""; sourceTree = "<group>";')

add(
    "phase-app-sources",
    "isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ("
    + ",".join(uid(str(f.relative_to(ROOT)) + ":app-build") for f in app_files)
    + "); runOnlyForDeploymentPostprocessing = 0;",
)
add("phase-app-frameworks", "isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;")
resource_build_ids = [uid("assets-build")] + [uid(str(f.relative_to(ROOT)) + ":sound-build") for f in sound_files]
add(
    "phase-app-resources",
    "isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ("
    + ",".join(resource_build_ids)
    + "); runOnlyForDeploymentPostprocessing = 0;",
)

add(
    "phase-test-sources",
    "isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ("
    + ",".join(uid(str(f.relative_to(ROOT)) + ":test-build") for f in test_files)
    + "); runOnlyForDeploymentPostprocessing = 0;",
)
add("phase-test-frameworks", "isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;")

add("test-proxy", f'isa = PBXContainerItemProxy; containerPortal = {uid("project")}; proxyType = 1; remoteGlobalIDString = {uid("target-app")}; remoteInfo = Jiaobei;')
add("test-dep", f'isa = PBXTargetDependency; target = {uid("target-app")}; targetProxy = {uid("test-proxy")};')

for scope in ["project", "app", "tests"]:
    for config in ["Debug", "Release"]:
        common = (
            "ALWAYS_SEARCH_USER_PATHS = NO; "
            "IPHONEOS_DEPLOYMENT_TARGET = 17.0; "
            "SDKROOT = iphoneos; "
            "SWIFT_VERSION = 5.0; "
            'SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"; '
            'TARGETED_DEVICE_FAMILY = "1,2"; '
            "ENABLE_TESTABILITY = YES; "
        )
        if config == "Debug":
            common += 'SWIFT_OPTIMIZATION_LEVEL = "-Onone"; SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG; '
        if scope == "app":
            common += (
                "PRODUCT_NAME = Jiaobei; "
                'PRODUCT_BUNDLE_IDENTIFIER = "$(BUNDLE_ID_PREFIX).Jiaobei"; '
                "GENERATE_INFOPLIST_FILE = YES; "
                "INFOPLIST_FILE = App/Info.plist; "
                'INFOPLIST_KEY_CFBundleDisplayName = "Jiaobei"; '
                "ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon; "
                "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor; "
                "CURRENT_PROJECT_VERSION = 1; "
                "MARKETING_VERSION = 1.0.0; "
                "CODE_SIGN_STYLE = Automatic; "
            )
        elif scope == "tests":
            common += (
                "PRODUCT_NAME = JiaobeiTests; "
                'PRODUCT_BUNDLE_IDENTIFIER = "$(BUNDLE_ID_PREFIX).Jiaobei.Tests"; '
                "GENERATE_INFOPLIST_FILE = YES; "
                'BUNDLE_LOADER = "$(TEST_HOST)"; '
                'TEST_HOST = "$(BUILT_PRODUCTS_DIR)/Jiaobei.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/Jiaobei"; '
                "CODE_SIGN_STYLE = Automatic; "
            )
        base_cfg = f'baseConfigurationReference = {uid("config-xcconfig")}; ' if scope == "project" else ""
        add(f"{scope}:{config}", f"isa = XCBuildConfiguration; {base_cfg}buildSettings = {{ {common} }}; name = {config};")
    add(
        f"{scope}:configs",
        f'isa = XCConfigurationList; buildConfigurations = ({uid(f"{scope}:Debug")},{uid(f"{scope}:Release")}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;',
    )

add(
    "target-app",
    f'isa = PBXNativeTarget; buildConfigurationList = {uid("app:configs")}; '
    f'buildPhases = ({uid("phase-app-sources")},{uid("phase-app-frameworks")},{uid("phase-app-resources")}); '
    f'buildRules = (); dependencies = (); name = Jiaobei; productName = Jiaobei; '
    f'productReference = {uid("product-app")}; productType = "com.apple.product-type.application";',
)
add(
    "target-tests",
    f'isa = PBXNativeTarget; buildConfigurationList = {uid("tests:configs")}; '
    f'buildPhases = ({uid("phase-test-sources")},{uid("phase-test-frameworks")}); '
    f'buildRules = (); dependencies = ({uid("test-dep")}); name = JiaobeiTests; productName = JiaobeiTests; '
    f'productReference = {uid("product-tests")}; productType = "com.apple.product-type.bundle.unit-test";',
)

add(
    "project",
    f'isa = PBXProject; attributes = {{ LastUpgradeCheck = 1600; TargetAttributes = {{ {uid("target-tests")} = {{ TestTargetID = {uid("target-app")}; }}; }}; }}; '
    f'buildConfigurationList = {uid("project:configs")}; compatibilityVersion = "Xcode 14.0"; '
    f'developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en,Base); '
    f'mainGroup = {uid("group-main")}; productRefGroup = {uid("group-products")}; '
    f'projectDirPath = ""; projectRoot = ""; targets = ({uid("target-app")},{uid("target-tests")});',
)

pbxproj = (
    "// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {};\n\tobjectVersion = 56;\n\tobjects = {\n"
    + "\n".join(objects)
    + f'\n\t}};\n\trootObject = {uid("project")};\n}}\n'
)
(PROJECT / "project.pbxproj").write_text(pbxproj)

schemes = PROJECT / "xcshareddata" / "xcschemes"
schemes.mkdir(parents=True, exist_ok=True)
app_ref = (
    f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid("target-app")}" '
    f'BuildableName="Jiaobei.app" BlueprintName="Jiaobei" ReferencedContainer="container:Jiaobei.xcodeproj"/>'
)
test_ref = (
    f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid("target-tests")}" '
    f'BuildableName="JiaobeiTests.xctest" BlueprintName="JiaobeiTests" ReferencedContainer="container:Jiaobei.xcodeproj"/>'
)

(schemes / "Jiaobei.xcscheme").write_text(
    f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
            {app_ref}
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
      <Testables>
         <TestableReference skipped="NO" parallelizable="NO">
            {test_ref}
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         {app_ref}
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         {app_ref}
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration="Debug"/>
   <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
"""
)

print(f"Generated {PROJECT} ({len(app_files)} app sources, {len(sound_files)} sounds, {len(test_files)} test files)")
