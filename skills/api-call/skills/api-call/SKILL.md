---
name: api-call
description: Call an HTTP API the way the team's Insomnia or Postman collection would, with its environment, auth and client certificate, and record the exchange as JSON, with a screenshot on request. Use when asked to run an API test step, check an endpoint in an environment, compare an endpoint across environments, or capture evidence of a request and its response.
---

# API call

Sends one GET (two with `--warm`, the first untimed) through the user's own collection tool setup and writes a record of the exchange, and an image of it when asked. The scripts are in `scripts/` under this skill's base directory; `call.py` is the entry point.

## What it needs

- Python 3.11 or later.
- Insomnia on this machine, with a global environment that holds the base URL (variable `baseUrl` unless told otherwise) and a collection whose top-level folder carries the API key or bearer auth, plus PowerShell 7 (`pwsh`); or Postman exports, an environment file and a collection file.
- For `--shot`: Chrome, Chromium or Edge.

## Run a step

```sh
python3 <base>/scripts/call.py --via insomnia --env "API - Test" --collection "API" \
  --expect 200 --warm --shot --out <dir> --name step1 GET /api/widgets/42
```

- `--via postman` takes the export files instead: `--env "<dir>/API - Test.postman_environment.json" --collection "<dir>/API.postman_collection.json"`. Secrets kept out of the export go in a `--vars` file, where every value is a secret wherever it is used; a client certificate is `--cert` and `--key`, in PEM.
- An API key or bearer token that resolves to an empty value stops the call before anything is sent. From Postman it usually means the `--vars` file is missing; from Insomnia, an empty variable or a sub-environment not chosen.
- Insomnia 13.5 and later store a folder's API key or bearer token, and a client certificate's file and passphrase, encrypted. The Insomnia source decrypts none of it: the call stops before anything is sent, and the message names what to add. `--auth-name` is the API key's name, and `--auth-var` the environment variable that holds the key's value or the token. `--cert-file` is the certificate, a `.pfx` or `.p12` file, and `--cert-pass-file` a text file that holds its passphrase, alone or among other words. Ask the user for the name, the variable and the two files. Never open, print or copy the passphrase file: the script reads it, and prints nothing from it.
- When the base URL holds an `@`, a failed call says only `the base URL holds credentials that could not be parsed or reached`, to quote none of it. Ask the user to check that its user and password are percent-encoded, and that the host is up.
- Environment, collection and folder names are matched exactly, in their own letter case. When one is not found, the message names those that differ from it only in letter case, else only in letter case or in characters it shows as escapes, else the closest. An escape such as `\u00a0`, a no-break space, is a character in the name itself. Never choose one yourself: a name in another letter case can be another environment, such as production. Ask the user which they mean.
- `--expect` is the status the step should return. A mismatch exits 3; the record and the image are still written. Report a mismatch as a finding; never retake until it passes. A redirect is recorded as its 3xx, never followed.
- `--warm` sends once untimed first, so a cold start after a deploy does not show in the timing.
- `--label` leads the image's title, such as `"After: Test (this change)"`. For a before-and-after pair, run the step twice, once per environment, with a label for each.
- In Git Bash on Windows, which is also the shell Claude Code's Bash tool uses there, write the path with a doubled leading slash, as `GET //api/widgets/42`, which `call.py` reads as `/api/widgets/42`. Or put `MSYS_NO_PATHCONV=1` in front of the command. Otherwise Git Bash turns `/api/widgets/42` into a Windows path such as `C:/Program Files/Git/api/widgets/42` before `call.py` starts, and `call.py` stops with exit 1 rather than send it. Either way, write the script's path, and every other file path, as `C:/Users/...`, which Git Bash passes on as written. With `MSYS_NO_PATHCONV=1` set, Git Bash converts no path at all, so Python reads `/c/Users/...` as `C:\c\Users\...`. A script path written that way is not found, and an `--out` folder written that way is made there without an error. `~`, `$HOME`, `$PWD` and `/tmp` are Git Bash paths too, and `cygpath -m` prints any of them in the `C:/` form.
- Only GET. Anything else is the user's to run.

## What comes out

`<dir>/<name>.json` is the record: the source, environment and collection, the method and path, the URL and request headers as sent with every credential as `********`, the client certificate's file name, the status, how long it took, when it was sent, the response headers and the body. With `--shot`, `<dir>/<name>.png` draws the same as a terminal shows it, with no title bar, and the `.html` it was captured from sits beside it. A `--label` opens the image as its first line. Add `--frame native` only when the user asks for a window title bar, or `--frame windows`, `mac` or `linux` for a particular one. The script prints one line of JSON with the status, the verdict and the file paths.

A credential is an API key's value, a bearer token, a basic-auth password, a templated header value other than a standard one such as `Accept` or `Content-Type`, or a password in the base URL, with every value substituted into it. A user that goes with no password, as in `https://TOKEN@host`, is one too. Hosts, paths, header names, key names and usernames beside a password are configuration, shown as resolved. So a key written into the base URL's path or query shows in the record and the image. A key belongs in the auth, as an API key in a query parameter. If a collection keeps one in the base URL, tell the user so.

The record is written before the screenshot is taken. If the screenshot fails, `<name>.json` is still written, without `png`, and the script exits 1 with a message naming the record and the status.

Look at every image before using it: the body is drawn as returned, so check it holds nothing that should not be shared.

## What happens next

The record and the image are files. Where they go is the user's call: a work item, a pull request, a message, a report. Say where they are and what they show, and ask when it is not already clear. If the ado-evidence skill is installed, it posts images with captions to an Azure DevOps work item.

## Rules

- Production calls only when the user asks for them, and only with inputs that do not return customer data.
- A GET is no proof that a call changes nothing. Some endpoints write on a GET, such as a duplicate check that registers an identifier it has not seen, answering 200 the first time. Before running a step, read the step, its notes included, and what is known about the endpoint for anything it creates, registers or changes. Logging the call does not count.
- When neither the step nor what is known about the endpoint says it writes, the step is an ordinary read: run it as written. Where it leaves the input to you, prefer one the system already holds to a made-up one.
- Outside production, when the endpoint can write, use an input that leaves the call a pure read, such as one the system already holds, and say so if it replaces the step's own. If none will, ask the user before calling it, and leave out `--warm`, which would send it twice.
- In production, never call an endpoint that can write, whatever its method or input. A value the system already holds does not make it safe there, since a mistyped one leaves a real record behind. Leave that step out, without offering to run it there with another value, and tell the user it is theirs to run. An ordinary read there is a production call like any other.
- Never print, log or pass a key, token or certificate passphrase anywhere. The sources keep them in their own process and refuse to print output that contains one; keep it that way.
- The sources read Insomnia's data and Postman's exports and never write them.
