#!/bin/bash
set -e
cd "$(dirname "$0")"

SDK=$(xcrun -sdk iphoneos --show-sdk-path)
CLANG=$(xcrun -sdk iphoneos --find clang++)

CXXFLAGS="-arch arm64 -isysroot $SDK -miphoneos-version-min=13.0 -O2 -fobjc-arc -std=c++17 -fno-exceptions -fno-rtti -Ivendor/imgui -Isrc"
LDFLAGS="-arch arm64 -isysroot $SDK -dynamiclib -install_name @rpath/ApexCheat.dylib -framework Foundation -framework UIKit -framework Metal -framework MetalKit -framework QuartzCore"

mkdir -p build

echo "[*] Compilando src..."
$CLANG $CXXFLAGS -c src/ue4.mm     -o build/ue4.o
$CLANG $CXXFLAGS -c src/overlay.mm -o build/overlay.o
$CLANG $CXXFLAGS -c src/main.mm    -o build/main.o

echo "[*] Compilando imgui..."
for f in imgui imgui_draw imgui_tables imgui_widgets; do
  $CLANG $CXXFLAGS -x objective-c++ -c vendor/imgui/$f.cpp -o build/$f.o
done
$CLANG $CXXFLAGS -c vendor/imgui/imgui_impl_metal.mm -o build/imgui_impl_metal.o

echo "[*] Enlazando dylib..."
$CLANG $LDFLAGS build/*.o -o ApexCheat.dylib

echo "[+] OK: ApexCheat.dylib"
ls -lh ApexCheat.dylib
