#!/bin/sh
# 받아쓰기 엔진(sherpa-onnx, Apache-2.0)과 번역 AI 엔진(llama.cpp, MIT)을 Vendor/ 에 마련한다. 용량이 커서 깃에는 넣지 않는다.
set -e
cd "$(dirname "$0")"
mkdir -p Vendor
if [ ! -d Vendor/sherpa-onnx.xcframework ] || [ ! -d Vendor/onnxruntime.xcframework ]; then
  rm -rf build/engine && mkdir -p build/engine
  curl -fL --retry 5 --retry-all-errors -o build/engine/a.tar.bz2 \
    https://huggingface.co/csukuangfj2/sherpa-onnx-libs/resolve/main/sherpa-onnx-v1.13.4-ios.tar.bz2
  echo "e03602895eee89aaac143848fa545f40f21376599e9116078e308c3b9b783199  build/engine/a.tar.bz2" | shasum -a 256 -c -
  tar xjf build/engine/a.tar.bz2 -C build/engine
  mv build/engine/build-ios/sherpa-onnx.xcframework Vendor/
  mv build/engine/build-ios/ios-onnxruntime/1.27.0/onnxruntime.xcframework Vendor/
  rm -rf build/engine
fi
if [ ! -d Vendor/llama.xcframework ]; then
  rm -rf build/llama && mkdir -p build
  git clone -q --depth 1 --branch v1.2.0 https://github.com/ggml-org/llama.cpp build/llama
  [ "$(git -C build/llama rev-parse HEAD)" = 7b923e60af99239b876f33c192b736623ab573cf ]
  (cd build/llama && ./build-xcframework.sh ios-sim ios-device > ../llama.log 2>&1) || { tail -40 build/llama.log; exit 1; }
  mv build/llama/build-apple/llama.xcframework Vendor/
  rm -rf build/llama
fi
