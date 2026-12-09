# Agents

## Decisions that are not yours to make

Some choices look like implementation detail but are promises to the people
who use what we ship. Never make them on the fly. Stop and ask, or implement
exactly what the relevant spec says.

This covers anything that touches safety or users' data:

- Security boundaries: site and process isolation, origins and sites, CORS,
  CSP, mixed content, sandboxing, what a child process may do.
- Users' data: cookies, storage, history, cache, downloads, credentials,
  permissions; what is kept, where, for how long, and when it is cleared.
- What leaves the machine: requests we make on our own (updates, telemetry,
  crash reports, prefetch), what they carry, and to whom.
- Trust: TLS and certificates, update and download verification, signing,
  what runs with whose rights.

Never approximate a standard's data or algorithm, for example a hand-picked
list standing in for the Public Suffix List, a partial MIME or charset
table, or a simplified spec algorithm. Use the real source, or ask.

When such a decision is agreed, say so in the commit message so it can be
found later. Don't bury it inside a large commit.
