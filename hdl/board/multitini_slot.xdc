# SPDX-License-Identifier: GPL-3.0-only
# The boards supply opposite idle levels on V18 and Y20. Keep unused B1
# slot inputs (including DMA IN) free of configuration-time user-mode pulls.
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLNONE [current_design]
set_property BITSTREAM.CONFIG.USR_ACCESS 0x41334231 [current_design]
set_property PULLTYPE NONE [get_ports {a2fpga_* a2ctrl_*}]
