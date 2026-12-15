# Official x64 command-line tools from https://developers.google.com/speed/webp/download
# Keep the executable hash in tablet_optimizer.dart and license notices in sync.
include(FetchContent)
if(POLICY CMP0135)
  cmake_policy(SET CMP0135 NEW)
endif()
FetchContent_Declare(mana_webp
  URL "https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0-windows-x64.zip"
  URL_HASH SHA256=48886f506b21f62e4661f0f4cbfca19800897c385128e8902542d29a950c93f1
  TLS_VERIFY ON
)
FetchContent_MakeAvailable(mana_webp)
install(FILES "${mana_webp_SOURCE_DIR}/bin/cwebp.exe"
  "${CMAKE_CURRENT_LIST_DIR}/licenses/libwebp-COPYING.txt"
  "${CMAKE_CURRENT_LIST_DIR}/licenses/libwebp-PATENTS.txt"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/webp" COMPONENT Runtime)
