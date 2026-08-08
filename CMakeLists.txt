#
# This file is part of atomvm_ztl.
#
# Copyright 2026 Kentaro Kuribayashi <kentarok@gmail.com>
#
# SPDX-License-Identifier: Apache-2.0
#

set(ATOMVM_ZTL_COMPONENT_SRCS
    "nifs/atomvm_ztl.c"
)

# WHOLE_ARCHIVE keeps the REGISTER_NIF_COLLECTION constructor from being
# discarded (requires esp-idf 5.x, which the manifest already demands)
idf_component_register(
    SRCS ${ATOMVM_ZTL_COMPONENT_SRCS}
    INCLUDE_DIRS "nifs/include"
    PRIV_REQUIRES "libatomvm" "avm_sys"
    WHOLE_ARCHIVE
)
