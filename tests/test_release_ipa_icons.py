import argparse
import plistlib
import zipfile


# Match the icon declarations and loose PNG names from the 1.1.1 release.
ICON_FILES = {
    "AppIcon60x60": "AppIcon60x60@2x.png",
    "AppIcon76x76": "AppIcon76x76@2x~ipad.png",
}
ICON_GROUPS = {
    "CFBundleIcons": ["AppIcon60x60"],
    "CFBundleIcons~ipad": ["AppIcon60x60", "AppIcon76x76"],
}


def check_release_icons(path):
    with zipfile.ZipFile(path) as ipa:
        plists = [
            name for name in ipa.namelist()
            if name.startswith("Payload/") and name.count("/") == 2
            and name.endswith(".app/Info.plist")
        ]
        if len(plists) != 1:
            raise ValueError("expected one main app Info.plist under Payload")

        prefix = plists[0].removesuffix("Info.plist")
        data = ipa.read(plists[0])
        if not data.lstrip().startswith(b"<?xml"):
            raise ValueError("main app Info.plist must be XML for signing tools")
        info = plistlib.loads(data)

        for group, expected in ICON_GROUPS.items():
            primary = info.get(group, {}).get("CFBundlePrimaryIcon", {})
            if primary.get("CFBundleIconName") != "AppIcon":
                raise ValueError(f"{group}: expected AppIcon asset catalog name")
            if primary.get("CFBundleIconFiles") != expected:
                raise ValueError(f"{group}: expected CFBundleIconFiles {expected}")
            for stem in expected:
                file = ICON_FILES[stem]
                if not ipa.read(prefix + file).startswith(b"\x89PNG\r\n\x1a\n"):
                    raise ValueError(f"{file}: expected bundled PNG")


def main():
    parser = argparse.ArgumentParser(description="Check icon compatibility in a final release IPA.")
    parser.add_argument("ipa", help="path to the finished IPA")
    args = parser.parse_args()
    try:
        check_release_icons(args.ipa)
    except (OSError, KeyError, ValueError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
        parser.exit(1, f"{args.ipa}: {error}\n")
    print("iPhone and iPad release icon declarations and PNGs passed.")


if __name__ == "__main__":
    main()
