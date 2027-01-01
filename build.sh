#!/bin/sh
# Rebuilds multiddnsd from the .c files. Needs a C compiler for 32-bit ARM. One
# program has to run on every model, so link it statically, with musl: glibc
# refuses to start on kernels older than the one it was built for.
#
#   CROSS=/path/to/bin/arm-buildroot-linux-musleabi- ./build.sh
#
# The one here was built with crosstools-arm-gcc-13.2-linux-5.15-musl-1.2.4
# from https://github.com/Asuswrt-Merlin/am-toolchains
set -e
cd "$(dirname "$0")"
"${CROSS:?set CROSS to the toolchain prefix}gcc" -march=armv7-a -mfloat-abi=soft -Os -Wall -Wextra -D_GNU_SOURCE \
	-static -ffunction-sections -fdata-sections -Wl,--gc-sections \
	-o multiddnsd multiddnsd.c conf.c addr.c http.c provider.c sched.c status.c
"${CROSS}strip" multiddnsd
# multiddns.sh accepts no other one
sed -i "s/^BIN_MD5=\"[0-9a-f]*\"/BIN_MD5=\"$(md5sum < multiddnsd | cut -d' ' -f1)\"/" multiddns.sh
