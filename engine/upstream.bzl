"""Pinned upstream source archives for io.gizlet.runtime-gmloader (SHA-256 verified)."""

load("@gizlet_os//third_party:pinned_files.bzl", "pinned_files_extension")

GMLOADER_VERSION = "0.1.0"
GMLOADER_COMMIT = "522d964025e8ecb739c5aeb0f57afaf6f7927849"
GMLOADER_ARCHIVE = "gmloader-next-522d964025e8.tar.gz"
GMLOADER_URL = "https://github.com/JohnnyonFlame/gmloader-next/archive/" + GMLOADER_COMMIT + ".tar.gz"
GMLOADER_SHA256 = "462a2b00c0cfd5c2dc0c48df4278e283f55ac3148164b5a41bfee4673f71bb35"

SDL2_VERSION = "2.32.10"
SDL2_ARCHIVE = "SDL2-2.32.10.tar.gz"
SDL2_URL = "https://github.com/libsdl-org/SDL/releases/download/release-2.32.10/" + SDL2_ARCHIVE
SDL2_SHA256 = "5f5993c530f084535c65a6879e9b26ad441169b3e25d789d83287040a9ca5165"

upstream = pinned_files_extension(
    name = "upstream",
    files = {
        GMLOADER_ARCHIVE: [GMLOADER_URL, GMLOADER_SHA256],
        SDL2_ARCHIVE: [SDL2_URL, SDL2_SHA256],
    },
    doc = "Provides SHA-256 pinned JohnnyonFlame/gmloader-next and SDL2 2.32.10 source archives.",
)
