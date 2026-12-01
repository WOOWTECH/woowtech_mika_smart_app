# Synthetic support classification

The user-visible `NRS-XX` is a snapshot of fixed presence categories, not a
diagnosis or a guarantee that a credential exists, is complete, or was saved.
It contains no names, counts, sizes, hashes, paths, contents, origins, or error
details. A failed listing or lock acquisition displays no code. The listing is
serialized with cooperating store operations and recovery-marker publication;
it may become stale as soon as the locks are released. Lock acquisition may
create the existing stable, credential-free lock files if absent.

`XX` is a hexadecimal bit mask. Bits 01 through 40 match Play 8e513d89:

| Bit | Presence category |
| --- | --- |
| 01 | base |
| 02 | staging |
| 04 | AtomicFile new |
| 08 | AtomicFile backup |
| 10 | recovery marker |
| 20 | reservation |
| 40 | archive |
| 80 | other sibling with the base filename followed by a dot (Direct addition) |

The extra bit does not classify arbitrary files elsewhere. Unknown sibling
artifacts block reading, writes, and duplicate-stage archiving; support
classification itself does not decrypt, repair, remove, move, or export files.
The pairing screen's initial read and its local recheck also block on a lone
legacy backup, avoiding the normal store reader's legacy restore at that entry.
Other existing store readers retain their legacy backup-restore behavior.
It cannot settle a server-side one-shot pairing outcome, recover missing keys,
or reconstruct incomplete/conflicting data. Seek qualified assistance while
keeping the app and local files; never send pairing codes, credentials, or files.
