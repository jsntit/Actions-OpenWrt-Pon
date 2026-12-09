#!/bin/bash
#
# 基于 P3TERX/Actions-OpenWrt 模板改造
# File name: diy-part1.sh
# Description: PonWrt DIY script part 1（在 feeds update 之前运行，cwd = ponwrt 根目录）
#
# 本仓库用途：把 pbs05/ponwrt 的 Airoha AN758x 平台编成固件。
# 这里只做「按需拉取额外插件」，默认只开 Airoha 状态页，其余全关贴近上游。
#
# ⚠ 模板原版会往 feeds.conf.default 追加 fw876/helloworld，这里刻意去掉了：
#   ponwrt 是 ImmortalWrt 系，feeds 里已有 immortalwrt/packages + immortalwrt/luci，
#   helloworld 里的 passwall / ssr-plus 等包与它们同名，索引里会出现两个同名
#   Package，scan.mk 按扫描顺序挑一个，行为不可预期。
#

set -o pipefail

echo "=========================================="
echo "拉取可选插件 (diy-part1.sh)"
echo "=========================================="

PKG_DIR="package/custom"
mkdir -p "$PKG_DIR"

clone() {  # clone <url> <dir> [branch]
  local url="$1" dir="$2" br="$3"
  [ -d "$dir" ] && { echo "已存在，跳过: $dir"; return 0; }
  echo "--- git clone $url -> $dir ---"
  if [ -n "$br" ]; then
    git clone --depth 1 -b "$br" "$url" "$dir" 2>&1 | tail -3
  else
    git clone --depth 1 "$url" "$dir" 2>&1 | tail -3
  fi
  if [ -d "$dir" ]; then
    echo "✅ 克隆成功: $dir"
    return 0
  fi
  echo "::error::克隆失败: $url"
  return 1
}

# ---------------------------------------------------------
# 插件开关
#
# ⚠ 开关和 .config 是两套东西，别混：
#   开关只决定「源码有没有被拉到 package/custom」，
#   .config 决定「编不编进去」。两处都要改才生效 ——
#   只开开关不改 config = 白拉；只改 config 不开开关 =
#   defconfig 把那个 =y 静默剔除（不报错，固件里就是没这个菜单）。
# ---------------------------------------------------------
ADD_AIROHA_NPU=true    # luci-app-airoha-npu：Airoha SoC 状态页（NPU/CPU/Frame Engine/PPE）
ADD_GECOOSAC=true      # gecoosac + luci-app-gecoosac：集客 AC 控制器（JS 增强版）

# 本分支（for-zhangbin）在 configs/*.config 里已经开了的包，feeds 里自带，不需要在这里 clone：
#     luci-app-frpc      ← immortalwrt/luci，本体 frpc 来自 immortalwrt/packages 的 net/frp
#     luci-app-zerotier  ← immortalwrt/luci，本体 zerotier 来自 immortalwrt/packages 的 net/zerotier
#     luci-app-homeproxy ← immortalwrt/luci，依赖 sing-box / firewall4 / kmod-nft-tproxy /
#                          ucode-mod-digest，全部在现有 feeds 或主仓库里
#   gecoosac 不在 feeds 里，必须靠下面的 ADD_GECOOSAC 开关 clone（见本文件末尾）。
#   保留下面几个变量只是为了「万一要换源」时有地方改，默认 false。
ADD_HOMEProxy=false    # 换成自己的 homeproxy 源时才置 true（默认用 feeds 里的）
ADD_PASSWALL2=false    # luci-app-passwall2（UI + openwrt-passwall-packages 后端）
ADD_OPENCLASH=false    # luci-app-openclash ⚠ 依赖 Ruby/Rust，编译极慢
ADD_MOSDNS=false       # luci-app-mosdns
ADD_LUCKY=false        # luci-app-lucky（DDNS + socat）

# ---------------------------------------------------------
# Airoha SoC 状态页（NPU 卸载 / CPU 频率 / Frame Engine / PPE 流表）
# 包名由目录名决定（luci.mk: PKG_NAME ?= $(notdir ${CURDIR})），
# 目录必须是 luci-app-airoha-npu，否则 config 里的符号对不上。
#
# 源用 luanmuc/luci-app-airoha-npu（rchen14b 的 fork 改进版）：
#   - 自带 po/zh_Hans 完整中文翻译（48 条）
#   - 无 rchen14b 那种「根目录 + 同名子目录」重复结构，feed 索引不会中断
#   - 修了 luci.mk 的 include 路径、加了独立 CPU 温度与 PLL 备用频率
# ---------------------------------------------------------
if [ "$ADD_AIROHA_NPU" = "true" ]; then
  if ! clone https://github.com/luanmuc/luci-app-airoha-npu "$PKG_DIR/luci-app-airoha-npu" main; then
    echo "::error::luci-app-airoha-npu 拉取失败，后续 defconfig 会静默剔除该包"
    exit 1
  fi
  # 包名校验：Makefile 必须存在，否则 buildroot 扫不到这个包
  if [ ! -f "$PKG_DIR/luci-app-airoha-npu/Makefile" ]; then
    echo "::error::$PKG_DIR/luci-app-airoha-npu/Makefile 不存在，包无法被索引"
    exit 1
  fi
  echo "   版本: $(grep -m1 '^PKG_VERSION' "$PKG_DIR/luci-app-airoha-npu/Makefile" 2>/dev/null)"

  # =========================================================
  # 关键：po 文件名必须改成 airoha-npu.po
  #   luci.mk 的 i18n 规则按 po 主名生成 lmo，运行时却按 LUCI_BASENAME
  #   （= airoha-npu）查找。上游两份 po 都叫 luci-app-airoha-npu.po，会生成
  #   luci-app-airoha-npu.zh-cn.lmo → 前端找不到 → 中文不生效。
  # =========================================================
  PODIR="$PKG_DIR/luci-app-airoha-npu/po"
  if [ -f "$PODIR/zh_Hans/luci-app-airoha-npu.po" ]; then
    # 确保 Language 头是 zh_Hans（上游头部缺该字段时 po2lmo 可能识别异常）
    grep -q '^"Language:' "$PODIR/zh_Hans/luci-app-airoha-npu.po" || \
      sed -i 's/^msgstr ""$/msgstr ""\n"Language: zh_Hans\\n"/' "$PODIR/zh_Hans/luci-app-airoha-npu.po"
    mv "$PODIR/zh_Hans/luci-app-airoha-npu.po" "$PODIR/zh_Hans/airoha-npu.po"
    echo "✅ po 改名: luci-app-airoha-npu.po -> airoha-npu.po（luci.mk 按 LUCI_BASENAME 查找）"
  fi
  if [ -f "$PODIR/es/luci-app-airoha-npu.po" ]; then
    mv "$PODIR/es/luci-app-airoha-npu.po" "$PODIR/es/airoha-npu.po"
  fi
  echo "   po/zh_Hans: $(ls -1 "$PODIR/zh_Hans/" 2>/dev/null | tr '\n' ' ')"
fi

# ---------------------------------------------------------
# homeproxy（immortalwrt/homeproxy：luci-app-homeproxy 一个包内含 UI + 守护进程，
# 依赖 +sing-box；sing-box 由 passwall2 的 openwrt-passwall-packages 或 feeds 提供）
# ---------------------------------------------------------
if [ "$ADD_HOMEProxy" = "true" ]; then
  clone https://github.com/immortalwrt/homeproxy "$PKG_DIR/homeproxy" master
fi

# ---------------------------------------------------------
# passwall2
# ⚠ 不要 clone xiaorouji/openwrt-passwall（v1 luci 仓库，现已 404）。
# ---------------------------------------------------------
if [ "$ADD_PASSWALL2" = "true" ]; then
  clone https://github.com/Openwrt-Passwall/openwrt-passwall2 "$PKG_DIR/openwrt-passwall2" main
  clone https://github.com/xiaorouji/openwrt-passwall-packages "$PKG_DIR/openwrt-passwall-packages" main
fi

# ---------------------------------------------------------
# openclash
# 仓库是 monorepo：根目录是 luci-app-openclash，需要把它拷出来
# ---------------------------------------------------------
if [ "$ADD_OPENCLASH" = "true" ]; then
  echo "::warning::OpenClash 会触发 Ruby/Rust 编译，耗时极长"
  clone https://github.com/vernesong/OpenClash "$PKG_DIR/OpenClash" master
  mv "$PKG_DIR/OpenClash/luci-app-openclash" "$PKG_DIR/luci-app-openclash" 2>/dev/null
  rm -rf "$PKG_DIR/OpenClash"
fi

# ---------------------------------------------------------
# mosdns
# ⚠ 只拷 luci-app-mosdns 子目录：仓库里还带 mosdns 本体与 v2ray-geodata，
#   两个都与 feeds 同名。本体用 feeds 的。
# ---------------------------------------------------------
if [ "$ADD_MOSDNS" = "true" ]; then
  MD_TMP="$(mktemp -d)/mosdns"
  if clone https://github.com/sbwml/luci-app-mosdns "$MD_TMP" v5 \
     && [ -f "$MD_TMP/luci-app-mosdns/Makefile" ]; then
    rm -rf "$PKG_DIR/luci-app-mosdns" "$PKG_DIR/geo2txt"
    cp -r "$MD_TMP/luci-app-mosdns" "$PKG_DIR/"
    # geo2txt 是 luci-app-mosdns 的硬依赖（LUCI_DEPENDS 里 +geo2txt），
    # feeds 里没有同名包，必须一起拷进来，否则索引时报
    # "has a dependency on 'geo2txt', which does not exist"
    if [ -f "$MD_TMP/geo2txt/Makefile" ]; then
      cp -r "$MD_TMP/geo2txt" "$PKG_DIR/"
      echo "✅ 已拷贝: geo2txt（luci-app-mosdns 依赖）"
    else
      echo "::warning::mosdns 仓库里没有 geo2txt，luci-app-mosdns 会缺这个依赖"
    fi
    echo "✅ 已拷贝: luci-app-mosdns（本体用 feeds）"
  else
    echo "::error::luci-app-mosdns 拉取失败或结构变化"
  fi
  rm -rf "$MD_TMP"
fi

# --- lucky ---
if [ "$ADD_LUCKY" = "true" ]; then
  clone https://github.com/sirpdboy/luci-app-lucky "$PKG_DIR/luci-app-lucky" main
fi

# ---------------------------------------------------------
# gecoosac（集客 AC 控制器，laipeng668 的 JS 增强版）
#
# 仓库是 monorepo，两个包必须**同时**放进去，缺一个就编不出来：
#   gecoosac/            → 守护进程。不编源码，直接下载 release 里的
#                          预编译二进制（ac_linux_arm64 等），按
#                          $(ARCH_PACKAGES) 选架构。an7581/an7583 都是
#                          aarch64_cortex-a53 → ac_linux_arm64（≈16MB）
#                          DEPENDS: @(aarch64||arm||...) +openssl-util +coreutils-timeout
#   luci-app-gecoosac/   → LuCI 界面，LUCI_DEPENDS 里带 +gecoosac
#                          +gecoosac-files +gecoosac-common
#                          （后两个是 gecoosac 的 PROVIDES，由它一起提供）
#
# ⚠ luci-app-gecoosac/Makefile 用的是绝对路径：
#       include $(TOPDIR)/feeds/luci/luci.mk
#   这一句**必须原样保留，不要改成 ../../luci.mk**。
#   本仓库把它放在 package/custom/luci-app-gecoosac/，往上两级是
#   package/luci.mk —— 那里根本不存在 luci.mk，改成相对路径会直接报
#   "package/luci.mk: No such file or directory"。
#   feeds 里的 luci-app-xxx 之所以能用 ../../luci.mk，是因为它们位于
#   feeds/luci/applications/ 下，往上两级正好是 feeds/luci/。
#
#   绝对路径成立的前提：LuCI 的 luci.mk 存在于 feeds/luci。
#   luci feed 是 ponwrt 的必备 feed，`feeds update` 之后一定会有；
#   本脚本虽在 feeds update 之前执行，但 Makefile 是到 package 扫描 /
#   编译阶段才被 include，那时 feeds 已经就绪，所以没问题。
# ---------------------------------------------------------
if [ "$ADD_GECOOSAC" = "true" ]; then
  GECO_TMP="$(mktemp -d)/gecoosac"
  if clone https://github.com/laipeng668/luci-app-gecoosac "$GECO_TMP" main \
     && [ -f "$GECO_TMP/gecoosac/Makefile" ] \
     && [ -f "$GECO_TMP/luci-app-gecoosac/Makefile" ] \
     && [ -f "$GECO_TMP/LICENSE" ]; then
    rm -rf "$PKG_DIR/gecoosac" "$PKG_DIR/luci-app-gecoosac"
    cp -r "$GECO_TMP/gecoosac" "$PKG_DIR/"
    cp -r "$GECO_TMP/luci-app-gecoosac" "$PKG_DIR/"

    # ⚠ 展平后必须补 LICENSE，并把 Makefile 里的相对路径改掉。
    #
    # gecoosac/Makefile 的 Build/Prepare 有一行：
    #     $(CP) ../LICENSE $(PKG_BUILD_DIR)/LICENSE
    # 它假设「包目录的上一级 = monorepo 根」，那边确实有 LICENSE。
    # 但本仓库把包展平到 package/custom/gecoosac/，上一级变成 package/custom/，
    # 没有 LICENSE → 编译期直接 cp: cannot stat '../LICENSE' 失败
    # （run 42564582673 实际就是这个错）。
    #
    # 修法：LICENSE 拷进包目录自身，并把 ../LICENSE 换成绝对定位 $(CURDIR)/LICENSE。
    # 用 $(CURDIR) 而不是 ./LICENSE，是因为 Build/Prepare 的 cwd 依赖调用方式，
    # CURDIR 是 make -C 进来的包目录，最不容易歧义。
    cp -f "$GECO_TMP/LICENSE" "$PKG_DIR/gecoosac/LICENSE"
    sed -i 's|\.\./LICENSE|$(CURDIR)/LICENSE|' "$PKG_DIR/gecoosac/Makefile"
    if grep -q '\.\./LICENSE' "$PKG_DIR/gecoosac/Makefile"; then
      echo "::error::gecoosac Makefile 里的 ../LICENSE 没替换成功，上游结构可能变了"
      exit 1
    fi

    echo "   gecoosac 版本: $(grep -m1 '^PKG_VERSION' "$PKG_DIR/gecoosac/Makefile" 2>/dev/null)"
    echo "   预编译二进制按 TARGET_ARCH_PACKAGES 选："
    echo "     aarch64_* → ac_linux_arm64   （an7581 / an7583 都是这条）"
  else
    echo "::error::gecoosac 拉取失败或仓库结构变化（需要 gecoosac/ 与 luci-app-gecoosac/ 两个子目录）"
    exit 1
  fi
  rm -rf "$GECO_TMP"
fi

# ---------------------------------------------------------
# 校验：默认开启的插件必须拉到，否则 defconfig 会静默剔除
# ---------------------------------------------------------
if [ "$ADD_AIROHA_NPU" = "true" ] && [ ! -d "$PKG_DIR/luci-app-airoha-npu" ]; then
  echo "::error::luci-app-airoha-npu 未拉到，config 里的 =y 会被 defconfig 剔除"
  exit 1
fi

if [ "$ADD_GECOOSAC" = "true" ]; then
  for d in gecoosac luci-app-gecoosac; do
    if [ ! -f "$PKG_DIR/$d/Makefile" ]; then
      echo "::error::$d 未拉到，config 里的 =y 会被 defconfig 剔除"
      exit 1
    fi
  done
fi

# ---------------------------------------------------------
# Airoha EN7581 MT7916 NPU 固件包：修 host python3 依赖
#
# 上游（Enceka cma-pool，commit 2fb14749）新增
# package/firmware/airoha-en7581-mt7916-npu-firmware，Build/Compile 用
# $(STAGING_DIR_HOST)/bin/python3 跑三个二进制补丁脚本，但 Makefile 里
# **没有** PKG_BUILD_DEPENDS:=python3/host。四个前提叠起来等于必然失败：
#
#   1. staging_dir/host/bin 里只有 tools/ 编出来的 host 工具；
#   2. immortalwrt/immortalwrt 的 tools/ 82 个条目里没有 python3；
#   3. 上游与本仓库的 configs/*.config 都是
#      "# CONFIG_PACKAGE_python3 is not set"；
#   4. python3/host 只有被 PKG_BUILD_DEPENDS 显式点名才会构建。
#
# → 干净 runner 上 Build/Compile 会以
#   ".../staging_dir/host/bin/python3: No such file or directory" 硬失败。
#
# 三个脚本只 import argparse / hashlib / struct / pathlib，全是标准库，
# 用 runner 自带的系统 python3 完全等价。本地已实测通过，且第三步脚本
# 内写死的 ORDERED_SHA256 校验链对上了 —— 说明前两步的输出与上游预期
# 逐字节一致，不是「能跑但结果不同」。
#
# 上游仓库没有任何 CI（Enceka/ponwrt 无 workflow run），这两个 commit 是
# 2026-12-07 才提交的，大概率没在干净环境验证过，所以这里自己兜住。
# ---------------------------------------------------------
NPU_MK="package/firmware/airoha-en7581-mt7916-npu-firmware/Makefile"
if [ -f "$NPU_MK" ]; then
  if grep -q 'STAGING_DIR_HOST)/bin/python3' "$NPU_MK"; then
    n=$(grep -c 'STAGING_DIR_HOST)/bin/python3' "$NPU_MK" || true)
    sed -i 's|\$(STAGING_DIR_HOST)/bin/python3|python3|g' "$NPU_MK"
    echo "✅ NPU 固件包：${n} 处 host python3 -> 系统 python3"
  else
    echo "ℹ NPU 固件包已不引用 \$(STAGING_DIR_HOST)/bin/python3（上游可能已修），跳过"
  fi
  # 默认三个子选项（TDMA_LENGTH_GUARD / PIPELINE_ORDER / TDMA_ENQUEUE_LOCK）
  # 都是 y，缺了补丁就不会跑，固件装的是未修复的原始镜像 —— 这里确认一下。
  for sym in AIROHA_MT7916_TDMA_LENGTH_GUARD AIROHA_MT7916_PIPELINE_ORDER AIROHA_MT7916_TDMA_ENQUEUE_LOCK; do
    # Makefile 里是 define Package/.../config 块内的 tab 缩进行（\tconfig XXX），
    # 不能用 ^config 去匹配行首 —— 那是 2026-12-09 首次构建时三条虚警的原因。
    if grep -qE "^[[:space:]]*config[[:space:]]+${sym}\b" "$NPU_MK"; then
      echo "   ${sym}: 存在于包定义（默认 y）"
    else
      echo "::warning::${sym} 不在 $NPU_MK 里，上游包结构可能变了"
    fi
  done
else
  echo "ℹ 未找到 $NPU_MK（源切回 pbs05 主线时正常，该包是 Enceka 分支新增），跳过"
fi

echo "=========================================="
echo "diy-part1.sh 完成"
echo "=========================================="
