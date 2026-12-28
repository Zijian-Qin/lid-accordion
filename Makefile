# 手风琴 (Lid Accordion) — 常用开发命令
#
# 环境要求：macOS 14+（部署目标）、Xcode 或 Command Line Tools（Swift 5.9+）。
# 运行 `make` 或 `make help` 可查看全部目标。
#
# 可用变量：
#   PROBE_ARGS=...     传给 accordion-probe 的参数（默认 --lid）
#   INSTALL_ARGS=...   传给 Scripts/install.sh 的参数（默认空，即安装到 ~/Applications）
#   PYTHON=...         生成图标时使用的 Python（默认 python3）

SHELL := /bin/bash
PYTHON ?= python3
PROBE_ARGS ?= --lid
INSTALL_ARGS ?=

.DEFAULT_GOAL := help
.PHONY: help build run test icon preview probe install clean

help:
	@printf '%s\n' \
		'手风琴 (Lid Accordion) — 常用命令' \
		'' \
		'  make build       release 构建，生成 build/手风琴.app（缺少图标时自动生成）' \
		'  make run         构建并打开应用（等价于 ./Scripts/run.sh）' \
		'  make test        运行 swift test 单元测试' \
		'  make icon        重新生成应用图标（Artwork/ 与 Resources/AppIcon.icns）' \
		'  make preview     离线渲染演示曲到 preview/valse-du-lid.wav' \
		'  make probe       构建并运行铰链探针（默认 --lid，可用 PROBE_ARGS 覆盖）' \
		'  make install     构建并安装到 ~/Applications/手风琴.app（旧版本自动备份）' \
		'  make clean       清理 .build/ 与 build/手风琴.app（保留预览、图标与已安装应用）' \
		'' \
		'示例：' \
		'  make probe PROBE_ARGS="--analyze"' \
		'  make install INSTALL_ARGS="--system"     # 安装到 /Applications（需要写权限）' \
		'' \
		'也可以直接运行 ./Scripts/build_app.sh、./Scripts/run.sh、./Scripts/install.sh --help。'

build:
	./Scripts/build_app.sh

run:
	./Scripts/run.sh

test:
	swift test

icon:
	$(PYTHON) Scripts/make_icon.py

preview:
	swift build --product accordion-probe
	.build/debug/accordion-probe --render-demo preview/valse-du-lid.wav

probe:
	swift build --product accordion-probe
	.build/debug/accordion-probe $(PROBE_ARGS)

install:
	./Scripts/install.sh $(INSTALL_ARGS)

clean:
	rm -rf .build build/手风琴.app
	@printf '已清理 .build/ 与 build/手风琴.app（保留 preview/、Artwork/、Resources/AppIcon.icns 与已安装的应用）\n'
