# Amiga 68040 disk and Workbench measurements

## What the board measured on A946

SysInfo 4.5b12 reported **1,913,459 bytes/s** on DH0 with the 68040 at
85.125 MHz, 16 MiB of Fast RAM and the ClassicWB FULL v28 hardfile. Workbench
was running at 640 × 256 in 16 colours.

| A946 workload | ATA read commands | Bytes read | ARM time reading SD | ARM time transferring sectors to the FPGA |
| --- | ---: | ---: | ---: | ---: |
| SysInfo DH0 capture | 121 | 7,864,832 | 549 ms | 647 ms |
| Reopen APPicons1 | 158 | 101,888 | 91 ms | 9 ms |
| First open of APPicons2 in the session | 127 | 83,968 | 60 ms | 7 ms |
| Scroll APPicons2 to the bottom and back | 0 | 0 | 0 ms | 0 ms |

SysInfo issued 120 reads of 128 sectors. The capture also contained one
single-sector read. The first and last reads were 6.30 seconds apart.
Intervals from publishing one sector to observing the next request summed to
5.01 seconds, including one 1.92-second gap. They include guest work,
idle time, clock crossings and ARM polling. The trace cannot assign that
time to the 68040 or to IDE alone.

The tester saw about 15 icons at a time in APPicons2. The initial icons
took about three seconds to appear. Scrolling the open drawer felt responsive
and generated no IDE traffic. APPicons2 issued 92 single-sector reads,
34 two-sector reads and one four-sector read. One gap between requests
lasted 13.14 seconds, so the first-to-last disk interval cannot serve
as a timer for displaying the icons. Reopening APPicons1 also took roughly
three seconds. A separate APPicons1 capture included multiple opens and is
excluded from the table.

Across each individual drawer capture, the ARM spent at most a tenth of a
second reading SD and uploading sectors. Increasing sequential read-ahead
cannot combine these separate small ATA commands. To locate the rest of the
opening delay, time directory enumeration, loading the icon objects and their
first display separately inside the guest. The current traces measure disk
service and do not distinguish those operations or blitter occupancy.

## What changed for A947

The 68040 exposes a single 256 MiB Zorro III board. The matching ARM firmware
recognizes the advertised capacity. See the [Amiga memory map](AMIGA_PLAN.md).

The ARM can now fetch all 128 sectors of a SysInfo read in one 64 KiB HDF
operation. The same captured requests would require 121 backend reads
instead of the 481 measured on A946. Short reads stay within the requested
sector count. The disk service also skips unused ATA registers and idle floppy
registers and avoids rereading a freshly committed sector journal before
applying it.

The FPGA uploads a 512-byte sector in 514 accepted native pulse and gap
edges. It also lets a 68040 longword read consume two consecutive words
from the Fast IDE FIFO in one bus transaction when both are available.
In the mixed-width simulated guest read into Chip RAM, paired reads cut data
strobes from 256 to 193 and the loop from 10,765 to 10,473 native clocks.
The FPGA change and the larger ARM read-ahead need a board measurement of
DH0 throughput. The same two drawer tests provide a separate latency comparison.
