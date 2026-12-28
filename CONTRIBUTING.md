# Contributing

A pull request is squash merged, so its title becomes the commit on `main`: write it as a
[Conventional Commit](https://www.conventionalcommits.org/).

A change that breaks an upgrade (see [compatibility](docs/compatibility.md)) needs `!` in that title:
`type(scope)!: what changes`. In a pull request the check reads only the title, not the commits of the branch. Editing
the title starts a new run; "Re-run jobs" on an older run still reads the old title.

Run `make check` before you push.
