#!/bin/bash -Ex
# SPDX-License-Identifier: GPL-2.0
# Copyright (C) 2025 Micron Technology, Inc. All rights reserved.
#
# Test daxctl famfs mode transitions and mode detection, targeting a
# cxl_test-backed dax device.
#
# NOTE: cxl_test backs its "memory" with a gen_pool region carved from high
# iomem space above iomem_resource.end. There is no real DRAM behind those
# pfns. Therefore this test does NOT exercise any code path that calls
# online_pages() on cxl_test memory. In particular there is no "-m system-ram"
# that runs without -N, and no explicit 'daxctl online-memory'.
#
# The 'system-ram -> famfs rejection' case below uses -N so that add_memory()
# runs but online_pages() does not. The rejection itself is a userspace-only
# check in reconfig_mode_famfs() (refuses when daxctl_memory is present), so
# it does not depend on the memory being onlined and is safe here.

rc=77
. $(dirname $0)/common

trap 'err $LINENO' ERR

modprobe -r cxl_test
modprobe cxl_test

rc=1

daxdev=""

check_fsdev_dax()
{
	modinfo fsdev_dax &>/dev/null && return 0
	grep -qF "fsdev_dax" "/lib/modules/$(uname -r)/modules.builtin" 2>/dev/null && return 0
	do_skip "fsdev_dax module not available"
}

find_daxdev()
{
	region_id="$("$DAXCTL" list -R |
		jq -r ".[] | select(.path | contains(\"cxl_acpi.0\")) | .id")"
	[[ $region_id ]] || do_skip "Unable to find a CXL region"

	daxdev=$("$DAXCTL" list -D -r "$region_id" |
		jq -er '.[0].chardev | .//""')
	[[ $daxdev ]] || do_skip "Unable to find a DAX device"
}

daxctl_get_mode()
{
	"$DAXCTL" list -d "$1" | jq -er '.[].mode'
}

ensure_devdax_mode()
{
	local mode
	mode=$(daxctl_get_mode "$daxdev")

	case "$mode" in
	devdax)      return 0 ;;
	famfs)       "$DAXCTL" reconfigure-device -m devdax "$daxdev" >/dev/null ;;
	system-ram)  "$DAXCTL" reconfigure-device -f -m devdax "$daxdev" >/dev/null ;;
	*)           err "$LINENO" ;;
	esac

	[[ $(daxctl_get_mode "$daxdev") == "devdax" ]]
}

test_famfs_mode_transitions()
{
	ensure_devdax_mode

	# devdax -> famfs
	"$DAXCTL" reconfigure-device -m famfs "$daxdev" >/dev/null
	[[ $(daxctl_get_mode "$daxdev") == "famfs" ]]

	# famfs -> famfs (re-enable in same mode)
	"$DAXCTL" reconfigure-device -m famfs "$daxdev" >/dev/null
	[[ $(daxctl_get_mode "$daxdev") == "famfs" ]]

	# famfs -> devdax
	"$DAXCTL" reconfigure-device -m devdax "$daxdev" >/dev/null
	[[ $(daxctl_get_mode "$daxdev") == "devdax" ]]

	# devdax -> devdax (re-enable in same mode)
	"$DAXCTL" reconfigure-device -m devdax "$daxdev" >/dev/null
	[[ $(daxctl_get_mode "$daxdev") == "devdax" ]]
}

test_json_output()
{
	ensure_devdax_mode
	[[ $("$DAXCTL" list -d "$daxdev" | jq -er '.[].mode') == "devdax" ]]

	"$DAXCTL" reconfigure-device -m famfs "$daxdev" >/dev/null
	[[ $("$DAXCTL" list -d "$daxdev" | jq -er '.[].mode') == "famfs" ]]

	"$DAXCTL" reconfigure-device -m devdax "$daxdev" >/dev/null
}

test_error_handling()
{
	"$DAXCTL" reconfigure-device -m famfs "$daxdev" >/dev/null

	# Invalid mode must be rejected
	if "$DAXCTL" reconfigure-device -m invalidmode "$daxdev" &>/dev/null; then
		err "$LINENO"
	fi

	"$DAXCTL" reconfigure-device -m devdax "$daxdev" >/dev/null
}

test_system_ram_rejects_famfs()
{
	ensure_devdax_mode

	# -N: bind kmem without onlining memory
	"$DAXCTL" reconfigure-device -N -m system-ram "$daxdev" >/dev/null
	[[ $(daxctl_get_mode "$daxdev") == "system-ram" ]]

	if "$DAXCTL" reconfigure-device -m famfs "$daxdev" &>/dev/null; then
		err "$LINENO"
	fi

	"$DAXCTL" reconfigure-device -f -m devdax "$daxdev" >/dev/null
	[[ $(daxctl_get_mode "$daxdev") == "devdax" ]]
}

check_fsdev_dax
find_daxdev

test_famfs_mode_transitions
test_json_output
test_error_handling
test_system_ram_rejects_famfs

check_dmesg "$LINENO"

modprobe -r cxl_test
