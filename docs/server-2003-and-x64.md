# Server 2003 and XP x64: test findings

What came up when support for NT 5.2 was added on 2026-12-24, with the screens that show it. [How it works](how-it-works.md#server-2003-and-x64-editions) has the technical side of the changes.

| Media | Hyper-V | VMware |
|---|---|---|
| XP Professional x64 Edition (SP1), English, volume licence | Desktop | Desktop |
| Server 2003 Enterprise SP2, English | Desktop | Desktop |

- [Setup stopped with error 14001](#setup-stopped-with-error-14001)
- [XP x64 reaches the desktop](#xp-x64-reaches-the-desktop)
- [Licence data of NT 5.2](#licence-data-of-nt-52)
- [Server 2003 stopped at logon with 0x80004005](#server-2003-stopped-at-logon-with-0x80004005)
- [Server 2003 reaches the desktop](#server-2003-reaches-the-desktop)
- [Interrupted setup](#interrupted-setup)
- [Faster copies](#faster-copies)
- [XP and 2000 did not change](#xp-and-2000-did-not-change)

## Setup stopped with error 14001

The first builds had no missing files and no registry errors, and started GUI setup. All four then stopped here:

![Server 2003 setup with a fatal error, 14001](../screenshots/46_w2k3_error_14001.png)

![XP x64 setup with the same error](../screenshots/47_xp_x64_error_14001.png)

`setuperr.log`, which setup offers to show, only repeats it:

![Setup log with the same message](../screenshots/48_xp_x64_setuperr_log.png)

14001 is an error of side-by-side assemblies. In NT 5.2, text-mode setup unpacks them from `ASMS01.CAB` to `WinSxS`, as `[asmcabs]` of `TXTSETUP.SIF` says. XP (x86) and 2000 have no such section, so the installer did not know it. Now it does what the section says, and setup goes on:

![Server 2003 setup past that point](../screenshots/49_w2k3_past_14001.png)

![XP x64 setup copying files](../screenshots/50_xp_x64_gui_setup.png)

## XP x64 reaches the desktop

In Hyper-V, and in VMware at 1024x768. Setup asked nothing, and the user was created:

![XP x64 desktop in Hyper-V](../screenshots/52_xp_x64_desktop_hyperv.png)

![XP x64 desktop in VMware](../screenshots/53_xp_x64_desktop_vmware.png)

`winver` shows build 3790 with SP1 and no evaluation notice:

![winver of XP x64](../screenshots/55_xp_x64_winver.png)

32-bit programs work. This is `SysWOW64\cmd.exe`, which sees an x86 processor (`PROCESSOR_ARCHITECTURE`) in an x64 Windows (`PROCESSOR_ARCHITEW6432`):

![32-bit command window in XP x64](../screenshots/56_xp_x64_32bit_program.png)

## Server 2003 stopped at logon with 0x80004005

With the assemblies in place, setup of Server 2003 ended without errors. Windows then refused to log on, in Hyper-V and in VMware:

![Windows Product Activation: a problem is preventing Windows from accurately checking the license](../screenshots/51_w2k3_activation_error.png)

The product key had been accepted, and all 1,575 program files in `system32` matched a catalogue signed by Microsoft. To find out whether the disc was to blame, the same disc, key and answers were given to Microsoft's own setup in another VM:

![Text-mode setup of Server 2003 copying files](../screenshots/54_w2k3_control_text_setup.png)

It logged on, so the fault was ours:

![Desktop of the control installation](../screenshots/57_w2k3_control_desktop.png)

Comparing both disks showed the same `software` and `default` registry before GUI setup, and one system file of another size: `dpcdll.dll`, the activation library. The disc has five files that expand to that name, for different kinds of licence:

| On the disc | Size of `dpcdll.dll` in it |
|---|---|
| `DPCDLL.DL_` | 139,264, the right one |
| `KNENTDPC.DL_` | 139,264 |
| `KNSTDDPC.DL_` | 139,264 |
| `KNEVLDPC.DL_` | 138,240 |
| `KNVLKDPC.DL_` | 138,240, the one that was installed |

They were expanded together, and the last one won. Now each one keeps the name that it has on the disc. None of the other seven discs in `isotests` has files that share a name.

## Server 2003 reaches the desktop

Setup asks nothing, and Windows restarts by itself into the new user. The page about security updates is part of Windows: the control installation shows it too.

![Server 2003 desktop in Hyper-V](../screenshots/58_w2k3_desktop_hyperv.png)

![Server 2003 desktop in VMware](../screenshots/59_w2k3_desktop_vmware.png)

`winver` says Enterprise Edition with SP2, and there is no evaluation notice:

![winver of Server 2003](../screenshots/60_w2k3_winver.png)

Windows was not activated in these tests, and may ask for it later.

## Licence data of NT 5.2

Found by reading `setupdd.sys` of both discs, so there is no screenshot of it. NT 5.2 packs the number of processors of `SystemPrefix` in another way than 2000 and XP, and writes the product suites (`Enterprise`) itself. The control installation below has the same number of processors and the same suites. The code for 2000 and XP would have written a wrong number, and no suite.

## XP and 2000 did not change

XP SP3 English and 2000 SP4 Spanish were built with the scripts of before and after. Of about 28,000 and 16,000 lines of the log (files, registry values and `BOOT.INI`), only two values differ: the disk signature in `MountedDevices`, and the random bits of `SystemPrefix`. Both change in every build.

They were built once more after the last two changes, the names in the cabinets and the threads of robocopy, with the same result.

## Interrupted setup

An XP x64 VM was turned off in the middle of GUI setup and started again. Setup went back to the beginning of that half, as it should, and then reached the desktop:

![XP x64 desktop after the interrupted setup](../screenshots/61_xp_x64_after_interruption.png)

## Faster copies

Robocopy uses one thread for each processor (`/MT`). On a computer with 22, copying the 8,548 files of the Server 2003 CD went from about 9 seconds to 3.6.
