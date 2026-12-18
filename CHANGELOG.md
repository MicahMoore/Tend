# Changelog

Each release has a section here; the release workflow publishes that section as the release notes.

## 1.0.0

The first release.

- **Full-screen app** (`tend`): a sidebar of lists and a keyboard-driven to-do list.
- **Lists that sort themselves**: Inbox, Today with This Evening, Upcoming, Anytime, Someday, Logbook and Trash.
- **Areas, projects and headings**, with a combined view of every to-do in an area (`v`), and rename, delete and move for projects and areas.
- **To-dos** with start dates, deadlines, tags, notes, checklists and repeats. Relative dates such as `fri`, `+3d` and `dec 25` are understood wherever a to-do is typed.
- **Tags and pinned filters**: every tag is listed in the sidebar; filters of one or more tags can be pinned, reordered and grouped into your own sections; sidebar headings fold.
- **Command line** (`tend add`, `tend today`, `tend done 2` ...) and **pipeline cmdlets** (`Get-TendTask`, `Add-TendTask`, `Set-TendTask`, `Complete-TendTask`, `Move-TendTask`, `Remove-TendTask`, `New-TendProject`, `New-TendArea`).
- **Plain markdown storage**: a folder per area, a file per project, a checkbox per to-do. Changes made to the files by other programs are picked up within a second.
- **Installer** for PowerShell 7 on Windows, macOS and Linux, and for Windows PowerShell 5.1.
