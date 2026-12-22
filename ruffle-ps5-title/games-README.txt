Ruffle5 — games folder
======================

Put Flash games here, then open Ruffle5: the menu lists them.

  games/dadnme.swf                 a game
  games/dadnme.png                 its picture on the menu (optional; any PNG, 16:9 looks best)
  games/Some Game/game.swf         or a game in its own folder (files it loads go beside it)...
  games/Some Game/cover.png        ...with its picture (cover.png or icon.png)

Shockwave / Director games work too: a .dcr file here, or the game's whole folder (its .dcr or
.dir movie, the .cct casts, Xtras, Projector.ini) as one folder in here:
  games/Some Shockwave Game/game.dcr ...   started by the movie Projector.ini names, else its .dcr
  games/Some Shockwave Game/cover.png      its picture (optional)

Web games (1.000.039): a text file with the game's web address, named <name>.url:
  games/Goku - Four-Star Road.url          one line: https://app.usecrayon.ai/play/...
  games/Some Web Game/game.url             or in its own folder, with a cover.png
They play in the web engine, BrowserPS5 RN (installed separately), and Ruffle5 opens again
afterwards. More lines if you like: title = ..., keys = arrows | wasd | off, fullscreen = off.

A USB drive works too: put the games in a folder called ruffle5 on it.
A game with no picture gets one from its own screen after 8 seconds of play (Settings > App >
Automatic covers), or when you pick "Cover" in the quick menu (hold OPTIONS in a game).

Controls: press Triangle on a game in the menu to change its controls, or Settings > Controls &
Sound > Controls for all games. They are saved in the "Custom Mappings" folder next to this one
(<game>.controls.txt, and "_All Games.controls.txt"), where the shipped presets are too; the
format is in controls.txt in the title folder if you want to edit one by hand.

When you update Ruffle5, copy the new eboot.bin (and sce_sys, and web) over the old ones — don't delete the
title folder: this games folder and Custom Mappings are in it.
