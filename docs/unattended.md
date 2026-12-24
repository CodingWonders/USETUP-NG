# Unattended GUI setup

There are two ways to run GUI setup without questions: let the script write the answers (`-Unattended`), or give it your own answer file (`-AnswerFile`). They cannot be combined.

## With -Unattended

```powershell
.\USETUPNG.ps1 -Source D:\iso\xp.iso -VhdPath D:\vm\xp.vhd -Unattended -UserName Alice -ComputerName ALICE-PC -Resolution 1024x768
```

**Using this option accepts the licence of Windows for you.**

### What you get

| Setting | Value |
|---|---|
| User | `-UserName`, an administrator **without a password**. The name can only have characters of the language of the media |
| Administrator account | **No password** |
| Computer name | `-ComputerName`, or `USETUPNG-` and a random number |
| Network | Default components, workgroup `WORKGROUP` |
| Time zone | The one of the computer that runs the script, or London if the media does not have it |
| Language and keyboard | Those of the media |
| Screen | `-Resolution` in 32-bit color, or what Windows chooses |
| Unsigned drivers | Installed without asking |
| Server licensing | Per server, 5 connections, which is what setup proposes |

Set passwords after the installation if other people can reach the computer.

### What happens, in order

1. GUI setup runs to the end without questions.
2. Windows restarts and logs on as Administrator, once.
3. `system32\usetupng.vbs` creates the user, adds it to the Administrators group, sets it to log on automatically, and restarts Windows.
4. Windows logs on as the new user.

The extra restart is there because GUI setup of these versions has no answer for creating users. The script finds the Administrators group by its SID, so it works in any language. XP keeps logging on as the new user at each start until you turn that off. Windows 2000 only does it this once, as the password is empty: after that, press Enter at the logon prompt.

### Windows 2000: the file cache is filled later

Windows keeps spare copies of its system files in `system32\dllcache`, and puts one back if a program replaces a system file. Windows 2000 fills that folder during GUI setup, under *Saves settings*. Copying the files is only a small part of that step. In Hyper-V, what makes it slow is [drawing the progress bar](troubleshooting.md#gui-setup).

With `-Unattended`, that work is left for later:

1. The answers have `SFCQuota=0` in `[SystemFileProtection]`, so setup leaves the cache empty.
2. Before the extra restart, `usetupng.vbs` sets the quota back to no limit, the usual value, and creates a one-time task for five minutes later.
3. By then Windows has restarted into the new user. The task runs `sfc /scannow` as the system account. You can keep working; *Windows File Protection* shows on the taskbar until it ends, after about a minute.

`sfc` takes the files from the hidden folder `C:\CD`. Leave that folder, and the computer on, until it has finished. If the task is missed, run `sfc /scannow` yourself; until then, Windows works normally but has to read replacements from `C:\CD`.

`sfc` ends with code 1 when all went well, so that is what the log of the Task Scheduler shows (`SchedLgU.txt` in the Windows folder). Do not add `/quiet`: in Windows 2000 it changes the settings of file protection instead of scanning.

This is only done for Windows 2000, and not with `-NoCdCopy`, as `sfc` would ask for the CD. With your own answer file, add the `[SystemFileProtection]` section yourself; the later steps are then up to you.

### Product keys

| Media | `-ProductKey` |
|---|---|
| XP with SP3, retail or OEM | Optional. Without it, setup continues as if you had left the key for later |
| XP with SP3, volume licence | Required |
| XP before SP3 | Required |
| Windows 2000 | Required |
| Server 2003, XP x64 | Required |

The key has to match the media: a retail key does not work with volume licence media, or the other way round. The script only checks the format, and GUI setup checks the key itself. Windows still has to be activated where it normally would.

> **Your key is stored in plain text** in `system32\$winnt$.inf` of the installation. It is also in `winnt.sif` in the work folder, if that one is kept. Remove them before you share a disk or a work folder.

## With your own answer file

```powershell
.\USETUPNG.ps1 -Source D:\iso\xp.iso -VhdPath D:\vm\xp.vhd -AnswerFile .\winnt.sif
```

The file has the usual format of `WINNT.SIF` or `UNATTEND.TXT`. The script carries its sections over to `$winnt$.inf`, which is where GUI setup reads its answers.

- Settings for text-mode setup, such as partitioning, have no effect. Use the parameters of the script.
- `$OEM$` folders are not copied, so `OemPreinstall=Yes` will not find its files.
- Keys in your `[Data]` section win over the ones the script writes.
- Save the file as ANSI, in the code page of the Windows you are installing.

### A minimal example

```ini
[Unattended]
UnattendMode=FullUnattended
UnattendSwitch=Yes
OemSkipEula=Yes
OemPreinstall=No
TargetPath=\WINDOWS

[GuiUnattended]
AdminPassword=*
OemSkipRegional=1
OemSkipWelcome=1
TimeZone=85

[UserData]
FullName="Alice"
OrgName=""
ComputerName=ALICE-PC
ProductKey="XXXXX-XXXXX-XXXXX-XXXXX-XXXXX"

[Identification]
JoinWorkgroup=WORKGROUP

[Networking]
InstallDefaultComponents=Yes
```

Windows 2000 calls the key `ProductID` instead of `ProductKey`, and its folder is `\WINNT`.

### Computers with only USB input

XP does not start USB keyboards and mice until GUI setup has installed devices. Microsoft's own setup is the same. With `UnattendMode=ProvideDefault`, a Welcome page appears before that point and nobody can press Next. Use `FullUnattended`, or no answer file at all.
