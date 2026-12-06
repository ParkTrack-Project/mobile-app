import argparse
import re
from pathlib import Path


RELEASES = Path("distribution/releases")
LOCALES = ("ru-RU", "en-US")
MAX_NOTE_LENGTH = 500
MAX_VERSION_CODE = 2_100_000_000


def read_release_version(release_tag):
    pubspec = Path("pubspec.yaml").read_text(encoding="utf-8")
    version = re.search(r"^version:[ \t]*(\S+)", pubspec, re.MULTILINE)
    if version is None:
        raise SystemExit("Version is missing in pubspec.yaml")

    version_name, separator, version_code = version[1].partition("+")
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?", version_name):
        raise SystemExit(f"Invalid release version in pubspec.yaml: {version_name}")
    if not separator or not re.fullmatch(r"[0-9]+", version_code):
        raise SystemExit(f"Invalid Android version code in pubspec.yaml: {version[1]}")
    if not 1 <= int(version_code) <= MAX_VERSION_CODE:
        raise SystemExit(f"Android version code must be between 1 and {MAX_VERSION_CODE}")
    if release_tag is not None and release_tag.removeprefix("v") != version_name:
        raise SystemExit(
            f"GitHub release tag {release_tag} must match pubspec.yaml version {version_name}"
        )

    print(f"Release version: {version_name} (Android version code {version_code})")
    return version_name


def read_notes(directory, errors):
    notes = {}
    for locale in LOCALES:
        path = directory / f"whatsnew-{locale}"
        try:
            content = path.read_text(encoding="utf-8").strip()
        except (OSError, UnicodeError) as error:
            errors.append(f"Cannot read release notes {path}: {error}")
            continue

        if not content:
            errors.append(f"Release notes are empty: {path}")
        elif len(content) > MAX_NOTE_LENGTH:
            errors.append(
                f"{path} contains {len(content)} characters; maximum is {MAX_NOTE_LENGTH}"
            )
        else:
            notes[path.name] = content
            print(f"{path}: {len(content)} characters")

    return notes


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--release-tag", help="Require this tag to match the app version")
    parser.add_argument("--stage-dir", type=Path, help="Write validated Play notes here")
    args = parser.parse_args()

    release_dir = RELEASES / read_release_version(args.release_tag)
    errors = []
    notes = read_notes(release_dir, errors)

    github_notes = release_dir / "github-release-notes.md"
    if not github_notes.is_file() or not github_notes.read_text(encoding="utf-8").strip():
        errors.append(f"GitHub release notes are missing or empty: {github_notes}")

    if errors:
        raise SystemExit("\n".join(errors))

    if args.stage_dir:
        args.stage_dir.mkdir(parents=True, exist_ok=True)
        for filename, content in notes.items():
            (args.stage_dir / filename).write_text(content, encoding="utf-8")


if __name__ == "__main__":
    main()
