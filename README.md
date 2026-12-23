# SideQuest game SDK for Godot 4

Leaderboards, achievements, screenshots and the signed-in player for games on [SideQuest](https://side-quest.bar) game stations, as a Godot addon in plain GDScript.

- **One autoload**, `SideQuest`. No export templates to rebuild, no dependencies. Works in C# projects too.
- **Never stops the game.** Every call is awaited and answers a `SideQuestResult` with `ok`.
- **Runs anywhere.** In the editor or on your own PC there is no token: every call answers `unavailable` at once, without a request.
- **Sends as little as it can.** An achievement that is already unlocked, or progress that didn't grow, is answered from memory. Requests are retried when the network blinks, and keep going while the game is paused.
- **Screenshots without a hitch**: the frame is encoded on a worker thread.

The API behind it is described in the developer guide on the SideQuest Stations website (**Developer → Guide → Leaderboards, achievements and the game API**).

## Install

1. Download the latest release from <https://github.com/SideQuestBar/gs-sdk-godot/releases> (or this repository as a ZIP).
2. Copy the `addons/sidequest` folder into your project, so that you have `res://addons/sidequest/plugin.cfg`.
3. In **Project → Project Settings → Plugins**, enable **SideQuest**.

Enabling the plugin adds the `SideQuest` autoload. If you'd rather not enable it, add `res://addons/sidequest/sidequest.gd` yourself in **Project Settings → Globals → Autoload**, named `SideQuest`.

Needs Godot 4.2 or later.

## Quick start

```gdscript
const FIRST_WIN := "9d2f8a44-1c0b-4f0e-8a67-3f1d2c4b5e66"
const COLLECTOR := "5f0c5b0e-6f3a-4a52-9d53-0b9e5f1b7a11"

func _ready() -> void:
	if SideQuest.has_player:
		$Welcome.text = "Welcome, %s!" % SideQuest.player_name

func _on_run_finished(score: int) -> void:
	# The leaderboard of the launch option the player picked.
	var result := await SideQuest.submit_score(score)
	if result.ok and "day" in result.data.improved:
		$Banner.text = "New best today! #%d" % result.data.rank.day

func _on_race_won() -> void:
	# Whenever the condition is met. Sent once, then answered from memory.
	SideQuest.unlock_achievement(FIRST_WIN)

func _on_coin_collected() -> void:
	SideQuest.set_achievement_progress(COLLECTOR, coins)
```

A call you don't need the answer of can be made without `await`: it is sent all the same.

## What the station tells your game

Read once at start-up from the `SIDEQUEST_*` environment variables the launcher sets:

| Property                   |                                                                   |
| -------------------------- | ----------------------------------------------------------------- |
| `SideQuest.available`      | `true` when there is a token. `false` in the editor without one.  |
| `SideQuest.has_player`     | `true` when a player is signed in, `false` for a guest.           |
| `SideQuest.player_name`    | Their name, or `""`.                                              |
| `SideQuest.player_id`      | Their id, or `""`.                                                |
| `SideQuest.game_id`        | Your game's id.                                                   |
| `SideQuest.launch_option`  | The launch option the player picked: `1`, `2`, … (`0` if none).   |
| `SideQuest.leaderboard_id` | The leaderboard that launch option shows, or `""`.                |

A guest still gets a token: leaderboards and achievements can be read, but scores and unlocks answer `no_player`.

## Results and errors

Every call returns a `SideQuestResult`:

```gdscript
var result := await SideQuest.submit_score(900)
if result.ok:
	print(result.data.rank)        # { "day": 1, "month": 3, "all": 12 }
else:
	print(result.error_code)       # "score_refused", "no_player", "network", …
	print(result.status)           # the HTTP status, 0 when no answer came
	print(result.error_message)
```

`data` is the API's answer as a `Dictionary` (an `Array` for lists) with `snake_case` keys and whole numbers as `int`. The `metadata` you sent with a score comes back exactly as you sent it.

| `error_code`                                                       |                                                                |
| ------------------------------------------------------------------ | -------------------------------------------------------------- |
| `unavailable`                                                      | No token: the game wasn't started by a station.                |
| `network`, `timeout`                                               | No answer, after the retries.                                  |
| `no_leaderboard`                                                   | No id given, and the launch option has no leaderboard.         |
| `no_player`                                                        | A guest: nobody is signed in on the station.                   |
| `player_session_ended`                                             | The player signed out while the game was running.              |
| `score_refused`                                                    | Outside the leaderboard's accepted range, or not a number.     |
| `not_found`                                                        | No leaderboard or achievement with that id in your game.       |
| `period_not_enabled`, `bad_period_key`, `no_goal`, `bad_request`   | The request doesn't fit the leaderboard or achievement.        |
| `not_an_image`, `too_large`, `rate_limited`                        | Screenshots: not PNG/JPEG/WebP, over 16 MiB, over 10 a minute. |
| `token_missing`, `token_invalid`, `token_expired`, `token_revoked` | The token isn't accepted.                                      |

None of them should stop the game: log it and play on. To log them all in one place:

```gdscript
SideQuest.request_failed.connect(func(result: SideQuestResult) -> void:
	push_warning("SideQuest: %s: %s" % [result.error_code, result.error_message]))
```

## API

### `submit_score(score, metadata = null, leaderboard = "", detail = "")`

Submits a score for the signed-in player. Only their best per ranking is kept, so send every score. `metadata` is anything JSON up to 1 KiB that you want back with the score; `leaderboard` defaults to `SideQuest.leaderboard_id`; `detail` is a short text about the run (the car, the character) that players see in parentheses next to the score, cut to 64 characters. A time is sent in **milliseconds**.

`data`: `stored`, `score`, `improved` (the rankings, of `day`, `month`, `year`, `all`, where this is the player's new best), and `best` and `rank`, their best and its place in each ranking.

### `get_leaderboard(period = "", limit = 10, offset = 0, leaderboard = "", key = "")`

One page of a leaderboard. `data`: `leaderboard`, `period`, `period_key`, `total`, `entries` and `me`, the player's own entry wherever it ranks (or `null`). An entry has `rank`, `player_id`, `name`, `score`, `detail` (or `null`), `achieved_at`, `metadata` and `me`. `key` asks for an earlier day, month or year (`2026-12-16`, `2026-11`, `2025`).

```gdscript
var page := await SideQuest.get_leaderboard("all", 5)
if page.ok:
	for entry in page.data.entries:
		print(entry.rank, " ", entry.name, " ",
			SideQuest.format_score(entry.score, page.data.leaderboard))
```

`format_score(score, leaderboard)` formats a score the way SideQuest shows it: `12,345 pts`, `1:02.345`.

### `get_leaderboards()`

Every leaderboard of your game, as an `Array`.

### `unlock_achievement(id, notify = true)`

Unlocks an achievement. `data`: `stored`, `unlocked`, `newly_unlocked`, `unlocked_at`, `progress`, `goal`. The station shows "Achievement unlocked" over the game; pass `notify = false` if your game shows its own.

### `set_achievement_progress(id, progress, notify = true)`

For achievements with a goal: the **total so far**, not the increase. Reaching the goal unlocks it.

### `get_achievements()`

Every achievement of your game, as an `Array`, with the player's `unlocked`, `unlocked_at` and `progress`, and the URL of its `icon`.

### `take_screenshot(viewport = null, quality = 0.9)`

Saves what is on screen to the player's gallery, like a screenshot taken with the controller's Share button: a victory screen, a photo mode, the final standings. At most 10 a minute per player.

### `upload_image(image, quality = 0.9)` and `upload_screenshot(bytes, content_type = "")`

The same for an `Image` of your own, or for an already encoded PNG, JPEG or WebP (up to 16 MiB).

### `get_me()`

What the platform knows about the token: `game`, `player`, `test_mode`, `expires_at`. Handy to check your setup.

### Signals

| Signal                                                          |                                                            |
| --------------------------------------------------------------- | ---------------------------------------------------------- |
| `achievement_unlocked(achievement_id, result: SideQuestResult)` | A call of your game just unlocked an achievement.          |
| `request_failed(result: SideQuestResult)`                       | A call failed, for any reason but `unavailable`.           |

### Settings

`SideQuest.timeout` (seconds, 10 by default) and `SideQuest.retries` (2 by default). `SideQuest.configure({...})` sets by hand what the environment variables provide (`api_url`, `token`, `username`, `player_id`, `game_id`, `launch_option`, `leaderboard`).

### C#

The autoload is a GDScript node, reachable from C# like any other:

```csharp
GetNode("/root/SideQuest").Call("unlock_achievement", FirstWin);
```

For calls whose answer you need, the simplest is a small GDScript node of your own that awaits the SDK and emits a signal your C# code listens to.

## Test on your own machine

On your listing's **Leaderboards** or **Achievements** tab, **Create a test token** and set the variables it shows in the shell you start Godot or your game from:

```bash
export SIDEQUEST_API_URL=https://…/api/game/v1
export SIDEQUEST_TOKEN=eyJhbGciOi…
export SIDEQUEST_USERNAME='Your Name'
godot --path .
```

A test token works like a station's, except that nothing it sends is stored: answers come back with `stored = false`. This repository is itself a Godot project: open it and run it to see every call (`demo/demo.gd`).

## Web exports

A web export can't read environment variables. Pass them in the URL of the page instead, lower-case, after the `#`: `index.html#sidequest_api_url=…&sidequest_token=…&sidequest_username=…`. The SDK finds them there by itself.

## Develop

```bash
GODOT=/path/to/godot tests/run.sh    # the SDK against a mock of the API (needs python3)
```

## License

MIT
