#!/usr/bin/env python3
"""Generate Notepad.xcodeproj (iOS/iPadOS app + Action Button ControlWidget extension +
macOS app + iOS & macOS unit tests) using only standard Python.

Signing team and bundle ID prefix are inherited from ../Config.xcconfig (which optionally
includes gitignored ../local.xcconfig) so no personal identifiers are committed.
"""
from pathlib import Path
import hashlib

ROOT = Path(__file__).resolve().parent.parent
PROJECT = ROOT / "Notepad.xcodeproj"
PROJECT.mkdir(exist_ok=True)


def uid(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()[:24].upper()


objects: list[str] = []


def add(name: str, value: str) -> None:
    objects.append(f"{uid(name)} = {{ {value} }};")


app_files = sorted((ROOT / "App").rglob("*.swift"))
shared_files = sorted((ROOT / "Shared").rglob("*.swift"))
controls_files = sorted((ROOT / "Controls").rglob("*.swift"))
mac_files = sorted((ROOT / "MacApp").rglob("*.swift"))
test_files = sorted((ROOT / "Tests").rglob("*.swift"))

# Cross-platform core Swift files shared with the macOS app target.
mac_shared_core_rels = {
    "App/ScratchpadStore.swift",
    "App/NotesCloudSync.swift",
    "Shared/NotepadURL.swift",
    "Shared/NoteExport.swift",
}

for f in app_files:
    rel = str(f.relative_to(ROOT))
    add(rel, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{rel}"; sourceTree = "<group>";')
    add(rel + ":app-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")
    if rel in mac_shared_core_rels:
        add(rel + ":mac-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")

for f in shared_files:
    rel = str(f.relative_to(ROOT))
    add(rel, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{rel}"; sourceTree = "<group>";')
    add(rel + ":app-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")
    add(rel + ":controls-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")
    if rel in mac_shared_core_rels:
        add(rel + ":mac-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")

for f in controls_files:
    rel = str(f.relative_to(ROOT))
    add(rel, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{rel}"; sourceTree = "<group>";')
    add(rel + ":controls-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")

for f in mac_files:
    rel = str(f.relative_to(ROOT))
    add(rel, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{rel}"; sourceTree = "<group>";')
    add(rel + ":mac-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")

for f in test_files:
    rel = str(f.relative_to(ROOT))
    add(rel, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{rel}"; sourceTree = "<group>";')
    add(rel + ":test-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")
    add(rel + ":mac-test-build", f"isa = PBXBuildFile; fileRef = {uid(rel)};")

add("config-xcconfig", 'isa = PBXFileReference; lastKnownFileType = text.xcconfig; name = Config.xcconfig; path = "../Config.xcconfig"; sourceTree = "<group>";')
add("assets", 'isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = "App/Assets.xcassets"; sourceTree = "<group>";')
add("assets-build", f'isa = PBXBuildFile; fileRef = {uid("assets")};')
add("assets-mac-build", f'isa = PBXBuildFile; fileRef = {uid("assets")};')
add("info-plist", 'isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = "App/Info.plist"; sourceTree = "<group>";')
add("app-entitlements", 'isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = "App/Notepad.entitlements"; sourceTree = "<group>";')
add("controls-info-plist", 'isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = "Controls/Info.plist"; sourceTree = "<group>";')
add("mac-info-plist", 'isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = "MacApp/Info.plist"; sourceTree = "<group>";')
add("mac-entitlements", 'isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = "MacApp/NotepadMac.entitlements"; sourceTree = "<group>";')
add("mac-release-entitlements", 'isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = "MacApp/NotepadMacRelease.entitlements"; sourceTree = "<group>";')

add("product-app", 'isa = PBXFileReference; explicitFileType = wrapper.application; path = "Notepad.app"; sourceTree = BUILT_PRODUCTS_DIR;')
add("product-controls", 'isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; path = "NotepadControls.appex"; sourceTree = BUILT_PRODUCTS_DIR;')
add("product-tests", 'isa = PBXFileReference; explicitFileType = wrapper.cfbundle; path = "NotepadTests.xctest"; sourceTree = BUILT_PRODUCTS_DIR;')
add("product-mac-app", 'isa = PBXFileReference; explicitFileType = wrapper.application; path = "Notepad.app"; sourceTree = BUILT_PRODUCTS_DIR;')
add("product-mac-tests", 'isa = PBXFileReference; explicitFileType = wrapper.cfbundle; path = "NotepadMacTests.xctest"; sourceTree = BUILT_PRODUCTS_DIR;')

add("embed-controls-build", f'isa = PBXBuildFile; fileRef = {uid("product-controls")}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy, ); }};')

add("group-app", "isa = PBXGroup; children = (" + ",".join(uid(str(f.relative_to(ROOT))) for f in app_files) + f',{uid("assets")},{uid("info-plist")},{uid("app-entitlements")}); name = App; sourceTree = "<group>";')
add("group-shared", "isa = PBXGroup; children = (" + ",".join(uid(str(f.relative_to(ROOT))) for f in shared_files) + '); name = Shared; sourceTree = "<group>";')
add("group-controls", "isa = PBXGroup; children = (" + ",".join(uid(str(f.relative_to(ROOT))) for f in controls_files) + f',{uid("controls-info-plist")}); name = Controls; sourceTree = "<group>";')
add("group-mac", "isa = PBXGroup; children = (" + ",".join(uid(str(f.relative_to(ROOT))) for f in mac_files) + f',{uid("mac-info-plist")},{uid("mac-entitlements")},{uid("mac-release-entitlements")}); name = MacApp; sourceTree = "<group>";')
add("group-tests", "isa = PBXGroup; children = (" + ",".join(uid(str(f.relative_to(ROOT))) for f in test_files) + '); name = Tests; sourceTree = "<group>";')
add("group-products", f'isa = PBXGroup; children = ({uid("product-app")},{uid("product-controls")},{uid("product-tests")},{uid("product-mac-app")},{uid("product-mac-tests")}); name = Products; sourceTree = "<group>";')
add("group-main", f'isa = PBXGroup; children = ({uid("config-xcconfig")},{uid("group-app")},{uid("group-shared")},{uid("group-controls")},{uid("group-mac")},{uid("group-tests")},{uid("group-products")}); name = Notepad; sourceTree = "<group>";')

add(
    "phase-app-sources",
    "isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ("
    + ",".join(uid(str(f.relative_to(ROOT)) + ":app-build") for f in app_files + shared_files)
    + "); runOnlyForDeploymentPostprocessing = 0;",
)
add("phase-app-frameworks", "isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;")
add("phase-app-resources", f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({uid("assets-build")}); runOnlyForDeploymentPostprocessing = 0;')
add(
    "phase-app-embed-extensions",
    f'isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 13; '
    f'files = ({uid("embed-controls-build")}); name = "Embed Foundation Extensions"; runOnlyForDeploymentPostprocessing = 0;',
)

add(
    "phase-controls-sources",
    "isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ("
    + ",".join(uid(str(f.relative_to(ROOT)) + ":controls-build") for f in controls_files + shared_files)
    + "); runOnlyForDeploymentPostprocessing = 0;",
)
add("phase-controls-frameworks", "isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;")
add("phase-controls-resources", "isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;")

mac_source_files = [
    f for f in (app_files + shared_files) if str(f.relative_to(ROOT)) in mac_shared_core_rels
] + mac_files
add(
    "phase-mac-sources",
    "isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ("
    + ",".join(uid(str(f.relative_to(ROOT)) + ":mac-build") for f in mac_source_files)
    + "); runOnlyForDeploymentPostprocessing = 0;",
)
add("phase-mac-frameworks", "isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;")
add("phase-mac-resources", f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({uid("assets-mac-build")}); runOnlyForDeploymentPostprocessing = 0;')

add(
    "phase-test-sources",
    "isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ("
    + ",".join(uid(str(f.relative_to(ROOT)) + ":test-build") for f in test_files)
    + "); runOnlyForDeploymentPostprocessing = 0;",
)
add("phase-test-frameworks", "isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;")

add(
    "phase-mac-test-sources",
    "isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ("
    + ",".join(uid(str(f.relative_to(ROOT)) + ":mac-test-build") for f in test_files)
    + "); runOnlyForDeploymentPostprocessing = 0;",
)
add("phase-mac-test-frameworks", "isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;")

add("controls-proxy", f'isa = PBXContainerItemProxy; containerPortal = {uid("project")}; proxyType = 1; remoteGlobalIDString = {uid("target-controls")}; remoteInfo = NotepadControls;')
add("controls-dep", f'isa = PBXTargetDependency; target = {uid("target-controls")}; targetProxy = {uid("controls-proxy")};')

add("test-proxy", f'isa = PBXContainerItemProxy; containerPortal = {uid("project")}; proxyType = 1; remoteGlobalIDString = {uid("target-app")}; remoteInfo = Notepad;')
add("test-dep", f'isa = PBXTargetDependency; target = {uid("target-app")}; targetProxy = {uid("test-proxy")};')

add("mac-test-proxy", f'isa = PBXContainerItemProxy; containerPortal = {uid("project")}; proxyType = 1; remoteGlobalIDString = {uid("target-mac-app")}; remoteInfo = NotepadMac;')
add("mac-test-dep", f'isa = PBXTargetDependency; target = {uid("target-mac-app")}; targetProxy = {uid("mac-test-proxy")};')

for scope in ["project", "app", "controls", "tests", "mac-app", "mac-tests"]:
    for config in ["Debug", "Release"]:
        if scope in ("mac-app", "mac-tests"):
            common = (
                "ALWAYS_SEARCH_USER_PATHS = NO; "
                "MACOSX_DEPLOYMENT_TARGET = 14.0; "
                "SDKROOT = macosx; "
                "SWIFT_VERSION = 5.0; "
                'SUPPORTED_PLATFORMS = "macosx"; '
                "ENABLE_TESTABILITY = YES; "
            )
        else:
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
                "PRODUCT_NAME = Notepad; "
                'PRODUCT_BUNDLE_IDENTIFIER = "$(NOTEPAD_BUNDLE_ID_PREFIX).Notepad"; '
                "GENERATE_INFOPLIST_FILE = YES; "
                "INFOPLIST_FILE = App/Info.plist; "
                "CODE_SIGN_ENTITLEMENTS = App/Notepad.entitlements; "
                'INFOPLIST_KEY_CFBundleDisplayName = "Notepad"; '
                "ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon; "
                "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor; "
                "CURRENT_PROJECT_VERSION = 10; "
                "MARKETING_VERSION = 1.6.1; "
                "CODE_SIGN_STYLE = Automatic; "
            )
        elif scope == "controls":
            common += (
                "IPHONEOS_DEPLOYMENT_TARGET = 18.0; "
                "PRODUCT_NAME = NotepadControls; "
                'PRODUCT_BUNDLE_IDENTIFIER = "$(NOTEPAD_BUNDLE_ID_PREFIX).Notepad.Controls"; '
                "GENERATE_INFOPLIST_FILE = YES; "
                "INFOPLIST_FILE = Controls/Info.plist; "
                'INFOPLIST_KEY_CFBundleDisplayName = "Notepad Controls"; '
                "CURRENT_PROJECT_VERSION = 10; "
                "MARKETING_VERSION = 1.6.1; "
                "SKIP_INSTALL = YES; "
                "APPLICATION_EXTENSION_API_ONLY = YES; "
                'LD_RUNPATH_SEARCH_PATHS = ("$(inherited)", "@executable_path/Frameworks", "@executable_path/../../Frameworks"); '
                "CODE_SIGN_STYLE = Automatic; "
            )
        elif scope == "tests":
            common += (
                "PRODUCT_NAME = NotepadTests; "
                'PRODUCT_BUNDLE_IDENTIFIER = "$(NOTEPAD_BUNDLE_ID_PREFIX).Notepad.Tests"; '
                "GENERATE_INFOPLIST_FILE = YES; "
                'BUNDLE_LOADER = "$(TEST_HOST)"; '
                'TEST_HOST = "$(BUILT_PRODUCTS_DIR)/Notepad.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/Notepad"; '
                "CODE_SIGN_STYLE = Automatic; "
            )
        elif scope == "mac-app":
            common += (
                "PRODUCT_NAME = Notepad; "
                "PRODUCT_MODULE_NAME = Notepad; "
                'PRODUCT_BUNDLE_IDENTIFIER = "$(NOTEPAD_BUNDLE_ID_PREFIX).Notepad"; '
                "GENERATE_INFOPLIST_FILE = YES; "
                "INFOPLIST_FILE = MacApp/Info.plist; "
                "CODE_SIGN_ENTITLEMENTS = MacApp/NotepadMac.entitlements; "
                'INFOPLIST_KEY_CFBundleDisplayName = "Notepad"; '
                "ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon; "
                "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor; "
                "COMBINE_HIDPI_IMAGES = YES; "
                "ENABLE_HARDENED_RUNTIME = YES; "
                "CURRENT_PROJECT_VERSION = 10; "
                "MARKETING_VERSION = 1.6.1; "
                "CODE_SIGN_STYLE = Automatic; "
            )
        elif scope == "mac-tests":
            common += (
                "PRODUCT_NAME = NotepadMacTests; "
                'PRODUCT_BUNDLE_IDENTIFIER = "$(NOTEPAD_BUNDLE_ID_PREFIX).Notepad.MacTests"; '
                "GENERATE_INFOPLIST_FILE = YES; "
                'BUNDLE_LOADER = "$(TEST_HOST)"; '
                'TEST_HOST = "$(BUILT_PRODUCTS_DIR)/Notepad.app/Contents/MacOS/Notepad"; '
                "CODE_SIGN_STYLE = Automatic; "
            )
        base_cfg = f'baseConfigurationReference = {uid("config-xcconfig")}; ' if scope == "project" else ""
        add(f"{scope}:{config}", f"isa = XCBuildConfiguration; {base_cfg}buildSettings = {{ {common} }}; name = {config};")
    add(
        f"{scope}:configs",
        f'isa = XCConfigurationList; buildConfigurations = ({uid(f"{scope}:Debug")},{uid(f"{scope}:Release")}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;',
    )

add(
    "target-controls",
    f'isa = PBXNativeTarget; buildConfigurationList = {uid("controls:configs")}; '
    f'buildPhases = ({uid("phase-controls-sources")},{uid("phase-controls-frameworks")},{uid("phase-controls-resources")}); '
    f'buildRules = (); dependencies = (); name = NotepadControls; productName = NotepadControls; '
    f'productReference = {uid("product-controls")}; productType = "com.apple.product-type.app-extension";',
)

add(
    "target-app",
    f'isa = PBXNativeTarget; buildConfigurationList = {uid("app:configs")}; '
    f'buildPhases = ({uid("phase-app-sources")},{uid("phase-app-frameworks")},{uid("phase-app-resources")},{uid("phase-app-embed-extensions")}); '
    f'buildRules = (); dependencies = ({uid("controls-dep")}); name = Notepad; productName = Notepad; '
    f'productReference = {uid("product-app")}; productType = "com.apple.product-type.application";',
)
add(
    "target-tests",
    f'isa = PBXNativeTarget; buildConfigurationList = {uid("tests:configs")}; '
    f'buildPhases = ({uid("phase-test-sources")},{uid("phase-test-frameworks")}); '
    f'buildRules = (); dependencies = ({uid("test-dep")}); name = NotepadTests; productName = NotepadTests; '
    f'productReference = {uid("product-tests")}; productType = "com.apple.product-type.bundle.unit-test";',
)
add(
    "target-mac-app",
    f'isa = PBXNativeTarget; buildConfigurationList = {uid("mac-app:configs")}; '
    f'buildPhases = ({uid("phase-mac-sources")},{uid("phase-mac-frameworks")},{uid("phase-mac-resources")}); '
    f'buildRules = (); dependencies = (); name = NotepadMac; productName = Notepad; '
    f'productReference = {uid("product-mac-app")}; productType = "com.apple.product-type.application";',
)
add(
    "target-mac-tests",
    f'isa = PBXNativeTarget; buildConfigurationList = {uid("mac-tests:configs")}; '
    f'buildPhases = ({uid("phase-mac-test-sources")},{uid("phase-mac-test-frameworks")}); '
    f'buildRules = (); dependencies = ({uid("mac-test-dep")}); name = NotepadMacTests; productName = NotepadMacTests; '
    f'productReference = {uid("product-mac-tests")}; productType = "com.apple.product-type.bundle.unit-test";',
)

add(
    "project",
    f'isa = PBXProject; attributes = {{ LastUpgradeCheck = 1600; TargetAttributes = {{ {uid("target-tests")} = {{ TestTargetID = {uid("target-app")}; }}; {uid("target-mac-tests")} = {{ TestTargetID = {uid("target-mac-app")}; }}; }}; }}; '
    f'buildConfigurationList = {uid("project:configs")}; compatibilityVersion = "Xcode 14.0"; '
    f'developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en,Base); '
    f'mainGroup = {uid("group-main")}; productRefGroup = {uid("group-products")}; '
    f'projectDirPath = ""; projectRoot = ""; targets = ({uid("target-app")},{uid("target-controls")},{uid("target-tests")},{uid("target-mac-app")},{uid("target-mac-tests")});',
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
    f'BuildableName="Notepad.app" BlueprintName="Notepad" ReferencedContainer="container:Notepad.xcodeproj"/>'
)
controls_ref = (
    f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid("target-controls")}" '
    f'BuildableName="NotepadControls.appex" BlueprintName="NotepadControls" ReferencedContainer="container:Notepad.xcodeproj"/>'
)
test_ref = (
    f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid("target-tests")}" '
    f'BuildableName="NotepadTests.xctest" BlueprintName="NotepadTests" ReferencedContainer="container:Notepad.xcodeproj"/>'
)
mac_app_ref = (
    f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid("target-mac-app")}" '
    f'BuildableName="Notepad.app" BlueprintName="NotepadMac" ReferencedContainer="container:Notepad.xcodeproj"/>'
)
mac_test_ref = (
    f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid("target-mac-tests")}" '
    f'BuildableName="NotepadMacTests.xctest" BlueprintName="NotepadMacTests" ReferencedContainer="container:Notepad.xcodeproj"/>'
)

(schemes / "Notepad.xcscheme").write_text(
    f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
            {controls_ref}
         </BuildActionEntry>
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

(schemes / "NotepadMac.xcscheme").write_text(
    f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
            {mac_app_ref}
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
      <Testables>
         <TestableReference skipped="NO" parallelizable="NO">
            {mac_test_ref}
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         {mac_app_ref}
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         {mac_app_ref}
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration="Debug"/>
   <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
"""
)

print(
    f"Generated {PROJECT} ({len(app_files)} iOS app, {len(controls_files)} control, "
    f"{len(mac_source_files)} macOS app, {len(test_files)} test files)"
)
