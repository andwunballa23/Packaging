# Packaging Automation Build

Open **Build Guide.html** and follow it from the top. Download it first (click the file, then the download button), because GitHub only shows the code.

| Folder | What it is |
|---|---|
| Access Justification.pdf | Every permission the project needs and why |
| Worker | Scripts for the packaging machine |
| Agents | Instructions for the three agents (also in the guide with copy buttons) |
| Knowledge | Two files to upload to the child agents |
| Tests | Automated tests for the scripts |

Never put server names, site codes or accounts in this repo. They go in `config.psd1` on the packaging machine.

Installer handling, SCCM steps and handoff files are based on [PackageFoundry by Biggoan1](https://github.com/Biggoan1/PackageFoundry).
