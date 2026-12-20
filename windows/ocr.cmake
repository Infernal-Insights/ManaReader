# Pinned, app-local fallback for PCs without Windows Japanese recognition.
# The helper processes only the already-rendered grayscale pixels.
include(FetchContent)
FetchContent_Declare(mana_tesseract
  URL "https://api.nuget.org/v3-flatcontainer/tesseract/5.2.0/tesseract.5.2.0.nupkg"
  URL_HASH SHA256=202d82fc7c7d8384df7da57206d5e1f456ccdabd648c46e67cdfaa3a911d4795
  TLS_VERIFY ON
)
FetchContent_MakeAvailable(mana_tesseract)
set(OCR_DEST "${INSTALL_BUNDLE_DATA_DIR}/ocr")
install(FILES
  "${mana_tesseract_SOURCE_DIR}/x64/tesseract50.dll"
  "${mana_tesseract_SOURCE_DIR}/x64/leptonica-1.82.0.dll"
  "${CMAKE_CURRENT_LIST_DIR}/licenses/ocr-notices.txt"
  "${CMAKE_CURRENT_LIST_DIR}/licenses/ocr-Apache-2.0.txt"
  "${CMAKE_CURRENT_LIST_DIR}/licenses/leptonica-license.txt"
  DESTINATION "${OCR_DEST}" COMPONENT Runtime)
function(ocr_language lang digest)
  set(model "${CMAKE_BINARY_DIR}/ocr/${lang}.traineddata")
  file(DOWNLOAD "https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/4.1.0/${lang}.traineddata"
    "${model}" EXPECTED_HASH "SHA256=${digest}" TLS_VERIFY ON TIMEOUT 120)
  install(FILES "${model}" DESTINATION "${OCR_DEST}" COMPONENT Runtime)
endfunction()
ocr_language(jpn 1f5de9236d2e85f5fdf4b3c500f2d4926f8d9449f28f5394472d9e8d83b91b4d)
ocr_language(jpn_vert bf1e2640954691797e2dc14f38533e601b59ee37958698ae0f0b81dc6f09c71b)
ocr_language(eng 7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2)

# CPU-only fallback for enclosed lettering missed by the first two passes.
# Download at build time. The worker never accesses the network.
option(MANA_MANGA_OCR "Bundle the Windows manga OCR fallback" ON)
if(MANA_MANGA_OCR AND FLUTTER_TARGET_PLATFORM STREQUAL "windows-x64")
  FetchContent_Declare(mana_ort
    URL "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/1.21.0/microsoft.ml.onnxruntime.1.21.0.nupkg"
    URL_HASH SHA256=359b4782cfa2e288e6c4bbb9da1c231b085fb8e0d149faf8c3c843f54576559b
    TLS_VERIFY ON)
  FetchContent_MakeAvailable(mana_ort)
  target_include_directories(mana_ocr SYSTEM PRIVATE "${mana_ort_SOURCE_DIR}/build/native/include")
  target_compile_definitions(mana_ocr PRIVATE MANA_MANGA_OCR NOMINMAX)
  set(NEURAL_DEST "${OCR_DEST}/manga")
  install(FILES
    "${mana_ort_SOURCE_DIR}/runtimes/win-x64/native/onnxruntime.dll"
    "${mana_ort_SOURCE_DIR}/LICENSE"
    "${mana_ort_SOURCE_DIR}/ThirdPartyNotices.txt"
    DESTINATION "${NEURAL_DEST}" COMPONENT Runtime)
  function(manga_asset source name digest)
    set(model "${CMAKE_BINARY_DIR}/ocr/manga/${name}")
    file(DOWNLOAD "https://huggingface.co/${source}/${name}" "${model}"
      EXPECTED_HASH "SHA256=${digest}" TLS_VERIFY ON TIMEOUT 300)
    install(FILES "${model}" DESTINATION "${NEURAL_DEST}" COMPONENT Runtime)
  endfunction()
  set(onnx_repo "onnx-community/manga-ocr-base-ONNX/resolve/f9023406bb2f6b17df67bc4a327c56ecd20611f0/onnx")
  manga_asset("${onnx_repo}" encoder_model_uint8.onnx a73e7a9959f3412f4d0ab60c8cd0f71c29e7e29a2e52a1e184ad6f2be3b892e3)
  manga_asset("${onnx_repo}" decoder_model_quantized.onnx 2e7177d2b0a59f1c612b694ed70c13971bee765cc2b2bc7bc9376e4753652f27)
  manga_asset("kha-white/manga-ocr-base/resolve/aa6573bd10b0d446cbf622e29c3e084914df9741"
    vocab.txt 344fbb6b8bf18c57839e924e2c9365434697e0227fac00b88bb4899b78aa594d)
endif()
