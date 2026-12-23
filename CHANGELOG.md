# Changelog

## 1.1.0

- `detail` in `submit_score` and in leaderboard entries: a short text about the run (the car, the character), shown in parentheses next to the score.
- Achievements can be called every frame: there is never more than one request per achievement on its way, progress reported meanwhile goes out once, as the highest value, and an achievement the platform refused isn't asked about again for a minute.
- With a test token, the player is you instead of a guest, and `game_id` is set: they are read from the token when the variables are missing. An achievement is newly unlocked once per run, as on a station.
- `take_screenshot` has the right colours in projects with HDR 2D on (Godot 4.4 or later), and always answers: it waited forever in headless mode, or while nothing changed on screen in low-processor mode.
- `upload_image` sends the image as it was when you called it. An empty one isn't sent, and a screenshot has a minute to upload.
- `format_score` rounds halves up, like the website: 2.5 is `3`.
- Web exports work in Firefox, which refused every request.

## 1.0.0

- First release: the environment, leaderboards, achievements, screenshots and `get_me`.
