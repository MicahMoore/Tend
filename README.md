# Tend

[![CI](https://github.com/MicahMoore/Tend/actions/workflows/ci.yml/badge.svg)](https://github.com/MicahMoore/Tend/actions/workflows/ci.yml)

A keyboard-driven to-do app for the terminal, written in PowerShell.
Your to-dos are plain markdown: one folder per area, one file per project, one checkbox per to-do.

![Tend showing the Today list, with a to-do opened to show its checklist](docs/today.png)

- **Lists that sort themselves** - Inbox, Today (with This Evening), Upcoming, Anytime, Someday, Logbook, Trash.
- **Areas, projects and headings** to group work.
- **Start dates, deadlines, tags, notes, checklists and repeating to-dos.**
- **Tags in the sidebar**, plus filters you pin, reorder and group into your own sections.
- **A full-screen app** (`tend`), **commands** (`tend add ...`, `tend today`) and **pipeline cmdlets** (`Get-TendTask | ...`).
- **No database.** Edit the files in any editor, sync them however you like, keep them in git or in a notes vault. The app picks up outside changes within a second.

## Contents

- [Install](#install)
- [Where your to-dos live](#where-your-to-dos-live)
- [First five minutes](#first-five-minutes)
- [How it is stored](#how-it-is-stored)
- [The app](#the-app)
- [Areas and projects](#areas-and-projects)
- [Tags and pinned filters](#tags-and-pinned-filters)
- [Commands](#commands)
- [Settings](#settings)
- [Development](#development)
- [Status](#status)
- [License](#license)

## Install

You need **PowerShell 7** (`pwsh`) on Windows or Linux. It should also work on macOS, but that isn't tested. On Windows, `winget install Microsoft.PowerShell` installs it.

1. Download `tend-<version>.zip` from the [latest release](https://github.com/MicahMoore/Tend/releases/latest) and unzip it.
2. Open PowerShell 7 in the unzipped folder and run the installer:

   ```powershell
   ./install.ps1
   ```

3. Open a **new** PowerShell window and run `tend`.

The installer copies the module into your user module folder, so no administrator rights are needed. On Windows it installs for both PowerShell 7 and Windows PowerShell.

**If Windows refuses to run the installer** ("running scripts is disabled" or "is not digitally signed"), the zip's files are still marked as downloaded from the internet. Clear that mark and allow local scripts, then run the installer again:

```powershell
Get-ChildItem -Recurse | Unblock-File
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

**To try it without installing**, load it for the current session only:

```powershell
Import-Module ./Tend/Tend.psd1
tend
```

**To update**, download the newer zip and run `./install.ps1` again. It replaces the program and leaves your to-dos alone.

**To uninstall**, delete the `Tend` folder from your module folder: `Documents\PowerShell\Modules` (and `Documents\WindowsPowerShell\Modules`) on Windows, `~/.local/share/powershell/Modules` on macOS and Linux. Your to-dos are separate files and stay where they are.

## Where your to-dos live

By default in a folder called `Tend` in your home folder. To use another folder - a synced one, or one inside a notes vault - set `TEND_HOME`.

On Windows, save it as a user setting (then close and reopen the terminal):

```powershell
[Environment]::SetEnvironmentVariable('TEND_HOME', 'C:\path\to\folder', 'User')
```

On macOS and Linux, add it to your PowerShell profile:

```powershell
Add-Content $PROFILE '$env:TEND_HOME = "/path/to/folder"'
```

`tend path` prints the folder in use.

Point it at a folder of its own: every `.md` file in that folder is read as a project and every subfolder as an area.

There is no undo, so keep the folder somewhere that is backed up or synced.

## First five minutes

Run `tend`. It opens on **Today**, with the lists in a sidebar on the left.

1. Press `n`, type `Call Sam #phone when:fri` and press Enter. That is a to-do with a tag and a start date, so it goes to Upcoming and will appear in Today on Friday.
2. Press `1` for the Inbox and `n` again to jot down something with no date. The Inbox is for things you haven't sorted yet.
3. With a to-do selected, press `t` to do it today, `s` to park it in Someday, or `w` to pick another day. Press space to complete it.
4. Press `P` to make a project and `A` to make an area. Press `m` on a to-do to move it into one.
5. Press Enter on a to-do to see its notes and checklist; `N` adds a note and `c` a checklist item.
6. Press `?` for every key, and `q` to quit.

To look around with example data first, run `tend sample` before opening the app. It only writes into an empty folder.

## How it is stored

```
~/Tend/
  Inbox.md                 to-dos you haven't sorted yet
  Tasks.md                 to-dos that belong to no project
  Trash.md                 deleted to-dos
  Filters.md               filters pinned to the sidebar
  Vacation.md              a project
  Work/                    an area is a folder
    Work.md                to-dos directly in the area
    Website Redesign.md    a project in the area
```

A project file:

```markdown
# Website Redesign

Free text is fine anywhere. Only checkboxes are to-dos.

- [ ] Agree on sitemap #design when:2026-12-07 due:2026-12-20
  Indented text under a to-do is its notes.
  - [x] indented checkboxes are its checklist
  - [ ] like this
- [x] Kickoff call done:2026-12-04

## Build
- [ ] Set up the repository
- [ ] Send status update when:2026-12-11 repeat:1w
```

| On the line | Meaning |
| --- | --- |
| `- [ ]` / `- [x]` / `- [-]` | open / done / canceled |
| `when:2026-12-08` | start date - shows in Today from that day, in Upcoming before it |
| `when:someday` | parked in Someday |
| `@evening` | with a `when:` date: listed under This Evening |
| `due:2026-12-20` | deadline |
| `repeat:3d` `2w` `1m` `1y` | completing it schedules the next one |
| `done:2026-12-07` | when it was completed (added for you) |
| `#tag` | a tag |
| `## Heading` | groups the to-dos below it within a project |

A project can carry `status: someday` or `status: completed` (and `due:`) in YAML frontmatter.
Folders whose names start with `.` or `_` are ignored.

When the app changes a to-do it rewrites that one line, with tags and dates moved to the end. Everything else in the file is left exactly as it was.

## The app

Run `tend`. Press `?` at any time for the full key list. It is longer than most windows, so its title shows where you are (`lines 1-24 of 68 -- more below`); scroll with the arrow keys, PgDn / PgUp or space, and press any other key to close it.

![The in-app help page](docs/help.png)

The keys used most:

| Key | Does |
| --- | --- |
| up / down, `j` / `k` | move |
| PgUp / PgDn, Home / End | move ten rows; first / last row |
| tab | switch between the sidebar and the list |
| left / right, `h` / `l` | go to the sidebar / the list |
| esc | in a list: to the sidebar; after a search: go back |
| `1` - `7` | jump to Inbox, Today, Upcoming, Anytime, Someday, Logbook, Trash |
| `n` | new to-do in the current list |
| space, `x` | complete / reopen (also ticks checklist items) |
| enter | on a to-do: show notes and checklist; on a project row: open it; in the sidebar: go into the list |
| `t` `e` `s` `a` | when: today, this evening, someday, anytime |
| `w` / `d` / `R` | set when / deadline / repeat |
| `r` | edit title, tags and dates in one line |
| `m` | move to another list (type to filter) |
| `J` / `K` | reorder |
| `N` / `c` | add a note / a checklist item |
| `r` / `D` on a checklist item | reword it / remove it (press enter on the to-do first to show its checklist) |
| `o` | open the file in `$EDITOR` at that to-do |
| `D`, delete | delete (to Trash) |
| `X` | cancel |
| `/` | search; `#tag` finds a tag, `#a #b` to-dos with both |
| `ctrl+r`, `ctrl+l`, F5 | reload |
| `q`, `ctrl+c` | quit |

While typing (a new to-do, a search, a rename): enter saves, esc cancels, left / right and Home / End move within the text, `ctrl+u` erases back to the start. In a picker, type to filter and use up / down to choose.

Anywhere you type a to-do you can add details inline, and dates can be relative:

```
Call Sam #phone when:fri due:dec-20 repeat:1w
```

Dates understood: `today`, `tonight`, `tomorrow`, `mon`..`sun`, `weekend`, `next week`, `+3d`, `2w`, `1m`, `dec 25`, `2026-12-25`, `someday`, `none`.

**Completing.** A completed to-do stays in its list for the rest of the day, dimmed and sorted to the bottom of its group, so a slip is easy to undo with space. From the next day it is in the Logbook. The sorting is only on screen; the line keeps its place in the file. Completing a repeating to-do creates the next one.

**Deleting.** A deleted to-do goes to the Trash list (`Trash.md`). Deleting it from there, and removing a checklist item, are permanent.

## Areas and projects

![An area showing its own to-dos and every to-do in its projects](docs/area.png)

An area is a folder; a project is a file in it (or at the top level, for a project with no area).

| Key | Does |
| --- | --- |
| `P` / `A` | new project (in the area being shown) / new area |
| `C` | complete the project being shown, or reopen it; completed projects move to the Logbook |
| `v` in an area | switch between a summary (the area's own to-dos and a list of its projects) and every to-do in the area, project by project, as pictured |
| `r` on a project or area | rename it |
| `m` on a project | move it to another area, or to no area |
| `D` on a project or area | delete it |

`r`, `m` and `D` apply with the sidebar cursor on the project or area, or on a project row in an area's list.

Renaming changes the file or folder name, and the `# Title` line at the top of the file if it matched. Moving a project moves its file into the other area's folder with everything in it.

Deleting asks first, then moves the file or folder - with everything in it - into a `.trash` folder inside your Tend folder. Nothing is destroyed: move it back out to restore it, or empty `.trash` yourself when you are sure.

## Tags and pinned filters

![The sidebar with pinned filters in sections, projects, and every tag](docs/filters.png)

Below the built-in lists the sidebar has three zones, each under a labelled rule: **Filters** (what you have pinned), **Projects** (areas and projects) and **Tags**. A zone with nothing in it isn't shown.

The Tags zone lists every tag on an open to-do, with a count. Select one to see its to-dos; select **All tags** to see them all, grouped by tag.

A **filter** is one or more tags - `#home #weekend` means to-dos carrying both - optionally followed by words to search for. To keep one at hand, open it (pick a tag, or press `/` and type it) and press `p`. It appears in the Filters zone, in a section called Pinned - or, once you have sections of your own, in whichever one you pick. Pinned exists only while something is pinned in it; sections you create stay until you delete them. A to-do created with `n` while a tag filter is showing gets its tags.

With the sidebar cursor on a pinned filter:

| Key | Does |
| --- | --- |
| `J` / `K` | move it down / up; at the edge of a section it hops into the next one |
| `m` | move it to another section (or a new one) |
| `r` | edit what it searches for |
| `p`, `D` | unpin it |

`S` adds a section (plain `s` works too while the cursor is in the sidebar). With the cursor on a section name, `J` / `K` reorder the sections, `r` renames it and `D` deletes it. Selecting a section shows all of its filters at once, one group each.

**Folding.** With the sidebar cursor on a heading - a filter section, an area, or All tags - press space to fold it away; it then shows how many entries it is hiding (`Work  + 1`). Space opens it again. What is folded is remembered between runs (in `.tend/folded.txt`, which is per-machine display state rather than part of your to-dos).

All of the pinning is stored in `Filters.md`, which you can also rearrange by hand - headings are sections, bullets are filters, and the order in the file is the order in the sidebar:

```markdown
# Filters

## Pinned
- #errand

## Contexts
- #phone
- #home #weekend
```

## Commands

![Adding, listing and completing to-dos from the PowerShell prompt](docs/commands.png)

Everything can also be done from the PowerShell prompt, without opening the app. If the app is open in another window it updates within a second.

```powershell
tend add Buy milk when:tomorrow          # dated to-dos skip the Inbox
tend add "Buy stamps #errand"            # quote # and @ - PowerShell treats them specially
tend add Draft copy -to "Website/Build"  # a project, an area, or Project/Heading

tend today                               # also: inbox upcoming anytime someday logbook trash
tend list Website                        # one project or area; partial names work
tend list Work -all                      # an area with the to-dos inside its projects too
tend search flights
tend tag errand                          # tend tag home weekend = both tags
tend tags                                # every tag in use, with counts

tend done 1 3                            # numbers come from the list you last printed
tend when 2 fri
tend due 2 dec 20
tend move 4 Vacation
tend note 2 Ask about the window seat
tend rm 5

tend pin phone -in Contexts              # pin a filter to the app's sidebar
tend unpin phone
tend filters                             # what is pinned, by section

tend new-project Hiring -in Work
tend rename "Website Redesign" -to "Site Relaunch"
tend move-project Hiring -to Home        # -to none takes it out of its area
tend delete-project Hiring               # delete-area too; both move to .trash

tend help                                # the full list
```

For scripts, the cmdlets pass to-dos down the pipeline as objects:

```powershell
Get-TendTask today -Tag errand | Complete-TendTask
Get-TendTask inbox | Where-Object Title -like '*invoice*' | Move-TendTask -To Work
Get-TendTask | Where-Object Due | Sort-Object Due | Format-Table Title, Due, Project
Get-Content ideas.txt | Add-TendTask
```

`Get-TendTask`, `Add-TendTask`, `Set-TendTask`, `Complete-TendTask`, `Move-TendTask`, `Remove-TendTask`, `New-TendProject`, `New-TendArea` - each has `Get-Help`.

## Settings

Tend is configured with environment variables.

| Variable | Does |
| --- | --- |
| `TEND_HOME` | the folder your to-dos live in (default `~/Tend`) |
| `EDITOR` or `VISUAL` | the editor `o` and `tend edit` open; without one, Windows opens the file in its default app and other systems use `nano` or `vi` |
| `NO_COLOR` | set to anything to turn colour off |

## Development

```powershell
git clone https://github.com/MicahMoore/Tend.git
cd Tend
./tests/Run-Tests.ps1
```

The tests need no framework. They cover date parsing, the markdown round trip, every list, every kind of edit, tags and pinned filters, the commands, and the full-screen app driven by scripted key presses. Each test uses a temporary folder, so they never touch your own to-dos.

| Path | What it is |
| --- | --- |
| `Tend/` | the module: `Store.ps1` reads and writes the markdown, `Views.ps1` builds the lists, `Filters.ps1` handles tags and pins, `Commands.ps1` is the command line, `Tui.ps1` is the full-screen app |
| `tests/Run-Tests.ps1` | the test suite |
| `install.ps1` | the installer |
| `build/Build-Release.ps1` | builds the release zip and its notes into `dist/` |
| `.github/workflows/` | CI and the release workflow |

**CI.** Every push to `main` and every pull request runs the checks on Linux and Windows with PowerShell 7, and on Windows PowerShell 5.1: the module manifest is validated, the tests run, and the module is installed and used from a fresh session.

**Releasing.** To cut a release:

1. Set `ModuleVersion` in `Tend/Tend.psd1`.
2. Add a `## <version>` section to `CHANGELOG.md`. It becomes the release notes.
3. Commit and push to `main`, then start the release in any of these ways:

   - On GitHub, open **Actions**, choose **Release**, press **Run workflow** and run it on `main`. This creates the tag for you.
   - On GitHub, open **Releases**, press **Draft a new release**, type a new tag such as `v1.1.0` and publish. The workflow attaches the zip and fills in the notes.
   - From a clone: `git tag v1.1.0` then `git push origin v1.1.0`.

The release workflow first checks that the version is new, then runs the CI checks, builds `tend-<version>.zip` and publishes it as a GitHub release.

A version can be released only once. If `ModuleVersion` hasn't been raised since the last release, the run fails at its first step with a message saying so, and the existing release is left untouched.

## Status

- The automated tests run on Linux and Windows (PowerShell 7 and Windows PowerShell 5.1). They drive the full-screen app with scripted keys rather than a real terminal window. macOS is not tested.
- Not there yet: undo, and correct column alignment for emoji or CJK text in titles.
- See [CHANGELOG.md](CHANGELOG.md) for what each release contains.

## License

[MIT](LICENSE). Use it, change it and share it freely; keep the copyright notice.
