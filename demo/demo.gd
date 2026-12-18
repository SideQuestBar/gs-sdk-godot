extends Control
## A round trip through the SDK. Run it with a test token in the environment
## (see the README) to see real answers; without one it shows that nothing
## breaks.

var _log: RichTextLabel


func _ready() -> void:
	_log = RichTextLabel.new()
	_log.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 24)
	add_child(_log)

	SideQuest.request_failed.connect(
		func(result: SideQuestResult) -> void:
			_say("[color=orange]%s: %s[/color]" % [result.error_code, result.error_message])
	)
	SideQuest.achievement_unlocked.connect(
		func(id: String, _result: SideQuestResult) -> void: _say("Unlocked %s" % id)
	)

	if not SideQuest.available:
		_say("Not on a station: no SIDEQUEST_TOKEN. Calls answer \"unavailable\".")
	elif SideQuest.has_player:
		_say("Welcome, %s!" % SideQuest.player_name)
	else:
		_say("Playing as a guest.")

	var me := await SideQuest.get_me()
	if me.ok:
		_say("Game: %s%s" % [me.data.game.title, " (test mode)" if me.data.test_mode else ""])

	var boards := await SideQuest.get_leaderboards()
	if boards.ok and not boards.data.is_empty():
		var board: Dictionary = boards.data[0]
		var score := await SideQuest.submit_score(1200, {"demo": true}, board.id)
		if score.ok:
			_say("Score sent. Rank: %s, stored: %s" % [score.data.rank, score.data.stored])
		var page := await SideQuest.get_leaderboard("", 5, 0, board.id)
		if page.ok:
			for entry in page.data.entries:
				_say("#%d %s %s" % [entry.rank, entry.name, SideQuest.format_score(entry.score, board)])

	var achievements := await SideQuest.get_achievements()
	if achievements.ok:
		for a in achievements.data:
			var progress := " (%d/%d)" % [a.progress, a.goal] if a.goal != null else ""
			_say("%s %s%s" % ["[x]" if a.unlocked else "[ ]", a.name, progress])

	var shot := await SideQuest.take_screenshot()
	if shot.ok:
		_say("Screenshot saved (stored: %s)." % shot.data.stored)


func _say(text: String) -> void:
	_log.append_text(text + "\n")
	print_rich(text)
