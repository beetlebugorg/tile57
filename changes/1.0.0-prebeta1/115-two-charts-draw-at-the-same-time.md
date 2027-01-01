<!-- area: Fixes -->
- **Two charts can draw their scenes at the same time.** Each chart may draw on a thread of its own, but all of them share the tiles that tile57 keeps, and one could remove a tile that another still read. That could end the program or show a wrong picture. One scene of a whole view now has these tiles for itself until it is ready, and the places of the symbols stay until the last scene that reads them.
- **One open chart no longer keeps all its tiles in memory.** The limit of 160 MB for the kept tiles worked only for a composition. It now works for a chart alone, too.
