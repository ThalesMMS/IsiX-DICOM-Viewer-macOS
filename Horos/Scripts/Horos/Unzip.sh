#!/bin/sh
# Expands the archives of Binaries/ that the application copies: the models of
# older databases, the Pages report templates and the portable viewer.
#
# Each archive is expanded aside and takes its place in Binaries/ with a rename,
# once it is whole. A stamp keeps the digest of the archive and the size and date
# of every file it gave, so a build with nothing new touches no file, and a file
# cut short, changed or missing is expanded again whatever its date.

set -e

# Two builds may share a checkout: the second waits and finds the work done.
if [ -z "${ISIX_UNZIP_LOCKED:-}" ]; then
    mkdir -p "$SRCROOT/Binaries/.unzip"
    ISIX_UNZIP_LOCKED=1 exec /usr/bin/lockf -k "$SRCROOT/Binaries/.unzip/lock" /bin/sh "$0"
fi

fail() {
    echo "error: $1" >&2
    exit 1
}

# stamp ARCHIVE FOLDER: what a complete expansion looks like on disk.
stamp() {
    /usr/bin/shasum -a 256 < "$1"
    find "$2" -type f -exec /usr/bin/stat -f '%z %m %N' {} + | LC_ALL=C sort
}

# expand ARCHIVE FOLDER [INTO]: puts in Binaries/ the FOLDER that ARCHIVE holds,
# or, with INTO, everything it holds, in FOLDER.
expand() {
    [ -f "$1" ] || fail "Binaries/$1 is missing"
    record=".unzip/$2.stamp"
    if [ -d "$2" ] && [ -f "$record" ] && [ "$(stamp "$1" "$2")" = "$(cat "$record")" ]; then
        return 0
    fi

    rm -rf .unzip/new .unzip/old
    mkdir .unzip/new
    unzip -qo "$1" -d ".unzip/new${3:+/$2}" < /dev/null || fail "Binaries/$1 could not be expanded (unzip status $?)"
    [ -d ".unzip/new/$2" ] || fail "Binaries/$1 does not hold $2"
    case "$2" in
        PAGES)
            rm -f .unzip/new/PAGES/._*
            ;;
        weasis)
            chmod -R 755 .unzip/new/weasis
            find .unzip/new/weasis -name __MACOSX -prune -exec rm -rf {} +
            # remove empty macOS app that prevents notarization
            rm -rf .unzip/new/weasis/viewer-mac.app
            ;;
    esac

    if [ -e "$2" ]; then
        mv "$2" .unzip/old
    fi
    mv ".unzip/new/$2" "$2"
    stamp "$1" "$2" > "$record"
    rm -rf .unzip/new .unzip/old
}

cd "$SRCROOT/Binaries"
expand DB_Previous_Models.zip DB_Previous_Models
expand PAGES.zip PAGES
expand OsiriXReport.template.zip "OsiriX Report.template"
# Local tools use the native validator. Each package must copy its own
# verified slice even when two builds share a checkout.
validator="$SRCROOT/Horos/Scripts/Horos/stage-dciodvfy.py"
/usr/bin/python3 "$validator" --arch arm64 || exit $?
if [ -n "${BUILT_PRODUCTS_DIR:-}" ]; then
    /usr/bin/python3 "$validator" --output "$BUILT_PRODUCTS_DIR/DICOMUtilities/dciodvfy" || exit $?
fi

set -- weasis-portable*.zip
[ $# -eq 1 ] || fail "Binaries holds more than one weasis-portable archive: $*"
expand "$1" weasis into
