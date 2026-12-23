extends Node
## The SDK against tests/mock_server.py. Run with tests/run.sh.

const BOARD := "b3177276-dd67-406d-aa14-94e7e814ed2a"
const GOAL_ACHIEVEMENT := "5f0c5b0e-6f3a-4a52-9d53-0b9e5f1b7a11"
const PLAIN_ACHIEVEMENT := "9d2f8a44-1c0b-4f0e-8a67-3f1d2c4b5e66"

var _failed := 0
var _checked := 0


func _ready() -> void:
	var api_url := OS.get_environment("MOCK_API_URL")
	if api_url.is_empty():
		push_error("MOCK_API_URL is not set: run tests/run.sh")
		get_tree().quit(2)
		return

	SideQuest.configure({})
	_check("unavailable without a token", not SideQuest.available)
	_check("nothing is sent", (await SideQuest.submit_score(10)).error_code == "unavailable")
	_check("no screenshot either", (await SideQuest.take_screenshot()).error_code == "unavailable")

	var settings := {
		"api_url": api_url + "/",
		"token": "test-token",
		"username": "Reese",
		"player_id": "p1",
		"game_id": "racer",
		"launch_option": "2",
		"leaderboard": BOARD,
	}
	SideQuest.configure(settings)
	_check("available", SideQuest.available and SideQuest.has_player)
	_check("environment", SideQuest.api_url == api_url and SideQuest.launch_option == 2)

	var me := await SideQuest.get_me()
	_check("me", me.ok and me.data.game.slug == "racer" and me.data.test_mode == false)
	_check("whole numbers are ints", me.ok and typeof(me.data.launch_option) == TYPE_INT)

	var score := await SideQuest.submit_score(1200, {"carColour": "red"}, "", "Skyline")
	_check("score", score.ok and score.data.stored and score.data.rank.day == 1)
	_check("improved", score.ok and "day" in score.data.improved and score.data.best.all == 1200)

	var page := await SideQuest.get_leaderboard("all", 5)
	_check("leaderboard", page.ok and page.data.period_key == "all" and page.data.me.score == 1200)
	_check("snake_case keys", page.ok and page.data.leaderboard.max_score == 1000000)
	_check("metadata keys are kept", page.ok and page.data.me.metadata.has("car"))
	_check("detail", page.ok and page.data.me.detail == "Skyline")
	_check("entries", page.ok and page.data.entries[0].player_id == "p1" and page.data.entries[0].me)

	var boards := await SideQuest.get_leaderboards()
	_check("leaderboards", boards.ok and boards.data[0].id == BOARD)

	var failures: Array[String] = []
	var on_failed := func(result: SideQuestResult) -> void: failures.append(result.error_code)
	SideQuest.request_failed.connect(on_failed)
	var refused := await SideQuest.submit_score(5000000)
	_check("refused", not refused.ok and refused.error_code == "score_refused" and refused.status == 400)
	_check("period", (await SideQuest.get_leaderboard("year")).error_code == "period_not_enabled")
	_check("nan", (await SideQuest.submit_score(NAN)).error_code == "score_refused")
	_check("request_failed", failures == ["score_refused", "period_not_enabled", "score_refused"])
	SideQuest.request_failed.disconnect(on_failed)

	var unlocked: Array[String] = []
	SideQuest.achievement_unlocked.connect(
		func(id: String, _result: SideQuestResult) -> void: unlocked.append(id)
	)
	var first := await SideQuest.unlock_achievement(PLAIN_ACHIEVEMENT)
	_check("unlock", first.ok and first.data.newly_unlocked and first.data.unlocked)
	var again := await SideQuest.unlock_achievement(PLAIN_ACHIEVEMENT)
	_check("unlock again, from memory", again.ok and again.data.unlocked and not again.data.newly_unlocked)

	var some := await SideQuest.set_achievement_progress(GOAL_ACHIEVEMENT, 37)
	_check("progress", some.ok and some.data.progress == 37 and not some.data.unlocked)
	var less := await SideQuest.set_achievement_progress(GOAL_ACHIEVEMENT, 20)
	_check("lower progress, from memory", less.ok and less.data.progress == 37)
	var done := await SideQuest.set_achievement_progress(GOAL_ACHIEVEMENT, 100)
	_check("goal reached", done.ok and done.data.unlocked and done.data.newly_unlocked)
	_check("signal", unlocked == [PLAIN_ACHIEVEMENT, GOAL_ACHIEVEMENT])
	_check("no goal", (await SideQuest.set_achievement_progress(PLAIN_ACHIEVEMENT, 3)).ok)
	_check("not found", (await SideQuest.unlock_achievement("nope")).error_code == "not_found")

	var list := await SideQuest.get_achievements()
	_check("achievements", list.ok and list.data.size() == 2 and list.data[1].progress == 100)

	var image := Image.create(64, 36, false, Image.FORMAT_RGBA8)
	image.fill(Color.CORNFLOWER_BLUE)
	var shot := await SideQuest.upload_image(image)
	_check("screenshot", shot.ok and shot.data.stored and shot.data.id == "shot-1")
	var raw := await SideQuest.upload_screenshot(image.save_png_to_buffer())
	_check("raw screenshot", raw.ok)
	var junk := await SideQuest.upload_screenshot(PackedByteArray([1, 2, 3]))
	_check("not an image", junk.error_code == "not_an_image")

	settings["token"] = "wrong"
	SideQuest.configure(settings)
	var denied := await SideQuest.get_me()
	_check("wrong token", denied.error_code == "token_invalid" and denied.status == 401)

	settings["api_url"] = "http://127.0.0.1:9/api/game/v1"
	SideQuest.configure(settings)
	SideQuest.retries = 0
	_check("dead connection", (await SideQuest.get_me()).error_code == "network")

	var board := {"format": "number", "decimals": 0, "unit": "pts"}
	_check("format number", SideQuest.format_score(12345, board) == "12,345 pts")
	_check("format decimals", SideQuest.format_score(3.14159, {"format": "number", "decimals": 2}) == "3.14")
	_check("format time", SideQuest.format_score(62345, {"format": "time", "decimals": 3}) == "1:02.345")
	_check("format hours", SideQuest.format_score(3723400, {"format": "time", "decimals": 1}) == "1:02:03.4")

	print("%d checks, %d failed" % [_checked, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


func _check(what: String, passed: bool) -> void:
	_checked += 1
	if not passed:
		_failed += 1
		printerr("FAILED: ", what)
