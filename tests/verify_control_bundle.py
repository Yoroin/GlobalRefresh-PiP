"""Fail packaging if the control and its host disagree about action routing."""
import argparse
import json
import plistlib
import subprocess
from pathlib import Path

APP = "com.yoroin.globalrefresh"
EXTENSION = "com.apple.widgetkit-extension"
HOST = [{"type": 1}]
WIDGET = [{"type": 3, "extensionPointIdentifier": EXTENSION}]
SWITCH = "SetSelfWindow"
REFRESH = "RefreshSelfControlStatus"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def validate(actions, module, symbols):
    widget = module == "RefreshWidget"
    required = {SWITCH: (True, HOST), "RefreshSelfStatus": (False, HOST)}
    if widget:
        required[REFRESH] = (False, WIDGET)
    else:
        require(REFRESH not in actions, "refresh must not be registered in the app")

    for name, (opens, targets) in required.items():
        action = actions.get(name, {})
        label = module + "." + name
        require(action.get("identifier") == name, label + ": missing identifier")
        require(action.get("fullyQualifiedTypeName") == label, label + ": wrong module")
        require(name in symbols, label + ": missing from executable")
        require(action.get("openAppWhenRun") is opens, label + ": unexpected foreground policy")
        require(action.get("allowedTargets") == targets, label + ": incorrect execution target")
        if name == SWITCH:
            require("com.apple.link.systemProtocol.SetValue" in action["systemProtocols"],
                    label + ": not a SetValueIntent")
            params = [(p["name"], p["isOptional"], p["valueType"]["primitive"]["wrapper"]["typeIdentifier"])
                      for p in action["parameters"]]
            require(params == [("value", False, 1), ("displayedLaunch", True, 0)],
                    label + ": invalid toggle arguments")
        else:
            require(action["parameters"] == [], label + ": unexpected refresh arguments")


def inspect(bundle, widget):
    module = "RefreshWidget" if widget else "pip_swift"
    with (bundle / "Info.plist").open("rb") as source:
        info = plistlib.load(source)
    expected = APP + (".widget" if widget else "")
    require(info["CFBundleIdentifier"] == expected, "wrong bundle: " + expected)
    require(info["CFBundleExecutable"] == module, "wrong executable: " + module)
    if widget:
        require(info["NSExtension"]["NSExtensionPointIdentifier"] == EXTENSION,
                "incorrect extension point")
    with (bundle / "Metadata.appintents/extract.actionsdata").open("rb") as source:
        actions = json.load(source)["actions"]
    symbols = subprocess.check_output(["strings", "-a", bundle / module]).decode(
        "utf-8", errors="replace").splitlines()
    validate(actions, module, symbols)
    return info["CFBundleVersion"], info["CFBundleShortVersionString"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="staged or unpacked widget edition .app")
    args = parser.parse_args()
    try:
        app_version = inspect(args.app, False)
        widget_version = inspect(args.app / "PlugIns/RefreshWidget.appex", True)
        require(app_version == widget_version, "different app and widget versions")
    except (KeyError, TypeError, ValueError, OSError, subprocess.CalledProcessError) as exc:
        parser.error(str(exc))
    print("PASS: control metadata, targets, executable and arguments", app_version[0],
          "(device registration and tap not tested here)")
