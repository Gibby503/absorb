import plistlib
import re
import sys
from pathlib import Path

fixture = Path(sys.argv[1])
output = Path(sys.argv[2])
flutter = Path(sys.argv[3])
orientations = [
    "UIInterfaceOrientationPortrait",
    "UIInterfaceOrientationPortraitUpsideDown",
    "UIInterfaceOrientationLandscapeLeft",
    "UIInterfaceOrientationLandscapeRight",
]

def scene(delegate):
    return {
        "UIApplicationSupportsMultipleScenes": False,
        "UISceneConfigurations": {
            "UIWindowSceneSessionRoleApplication": [{
                "UISceneConfigurationName": "Probe",
                "UISceneDelegateClassName": delegate,
            }],
        },
    }

native = {
    "CFBundleDisplayName": "UIKit Probe",
    "CFBundleName": "DuoNativeProbe",
    "CFBundlePackageType": "APPL",
    "CFBundleExecutable": "$(EXECUTABLE_NAME)",
    "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
    "CFBundleVersion": "1",
    "CFBundleShortVersionString": "1.0",
    "CFBundleDevelopmentRegion": "en",
    "UILaunchScreen": {},
    "UIApplicationSceneManifest": scene("$(PRODUCT_MODULE_NAME).ProbeSceneDelegate"),
    "CADisableMinimumFrameDurationOnPhone": True,
    "UISupportedInterfaceOrientations": orientations,
    "UISupportedInterfaceOrientations~ipad": orientations,
}
(output / "NativeInfo.plist").write_bytes(plistlib.dumps(native))

runner = flutter / "ios/Runner"
plist = runner / "Info.plist"
manifest = plistlib.loads(plist.read_bytes())
manifest.pop("UIMainStoryboardFile", None)
manifest["CFBundleDisplayName"] = "Flutter Probe"
manifest["UIApplicationSceneManifest"] = scene("$(PRODUCT_MODULE_NAME).SceneDelegate")
manifest["CADisableMinimumFrameDurationOnPhone"] = True
manifest["UISupportedInterfaceOrientations"] = orientations
manifest["UISupportedInterfaceOrientations~ipad"] = orientations
plist.write_bytes(plistlib.dumps(manifest))

project = flutter / "ios/Runner.xcodeproj/project.pbxproj"
source = project.read_text()
source, count = re.subn(
    r"PRODUCT_BUNDLE_IDENTIFIER = [^;]+;",
    "PRODUCT_BUNDLE_IDENTIFIER = com.gibby503.duolaunchprobe.flutter;",
    source,
)
assert count >= 3
source = re.sub(r"IPHONEOS_DEPLOYMENT_TARGET = [^;]+;", "IPHONEOS_DEPLOYMENT_TARGET = 15.0;", source)
project.write_text(source)

pubspec = flutter / "pubspec.yaml"
pubspec.write_text("""name: duo_flutter_probe
version: 1.0.0+1
environment:
  sdk: ^3.13.0
dependencies:
  flutter:
    sdk: flutter
""")
for name in ("AppDelegate", "SceneDelegate"):
    (runner / f"{name}.swift").write_bytes((fixture / f"FlutterProbe{name}.swift").read_bytes())
(flutter / "lib/main.dart").write_bytes((fixture / "main.dart").read_bytes())
