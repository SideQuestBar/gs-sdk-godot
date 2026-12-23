extends Node
## SideQuest game SDK: leaderboards, achievements, screenshots and the
## signed-in player on SideQuest game stations.
##
## Enabling the plugin adds this script as the [code]SideQuest[/code] autoload.
## Every call is awaited and answers a [SideQuestResult]; none of them ever
## stops the game:
## [codeblock]
## var result := await SideQuest.submit_score(12345)
## if result.ok and "day" in result.data.improved:
##     print("New best today! #", result.data.rank.day)
## [/codeblock]
## Calls can also be fired without [code]await[/code] when the answer doesn't
## matter: [code]SideQuest.unlock_achievement(FIRST_WIN)[/code].
## [br][br]
## Away from a station there is no token: [member available] is
## [code]false[/code] and every call answers [code]unavailable[/code] at once,
## without a request.
## [br][br]
## Answers are the API's JSON with [code]snake_case[/code] keys and whole
## numbers as [int] ([code]result.data.newly_unlocked[/code],
## [code]entry.rank[/code]).

## An achievement was unlocked by a call of this game, just now.
signal achievement_unlocked(achievement_id: String, result: SideQuestResult)
## A call failed, for any reason but [code]unavailable[/code]: a place to log.
signal request_failed(result: SideQuestResult)

const PERIODS := ["day", "month", "year", "all"]

const _VERSION := "1.1.0"
const _MAX_IDLE_REQUESTS := 4

## Seconds before a request is given up.
var timeout := 10.0
## Extra attempts after a network error, a timeout or a 5xx answer.
var retries := 2

## [code]SIDEQUEST_API_URL[/code] without a trailing slash, or empty.
var api_url := ""
## The signed-in player's name, or empty for a guest.
var player_name := ""
## The signed-in player's id, or empty for a guest.
var player_id := ""
## The game's id (its package folder name).
var game_id := ""
## The launch option the player picked (1, 2, …), or 0.
var launch_option := 0
## The id of the leaderboard that launch option shows, or empty.
var leaderboard_id := ""

## Whether the game has a token: [code]false[/code] away from a station.
var available: bool:
	get:
		return not api_url.is_empty() and not _token.is_empty()

## Whether a player is signed in on the station ([code]false[/code] for a guest).
var has_player: bool:
	get:
		return not player_id.is_empty()

var _token := ""
var _idle: Array[HTTPRequest] = []
# What the platform already has, so that repeating an unlock costs nothing.
var _achieved := {}


func _init() -> void:
	# A score is often sent from a pause or game-over screen.
	process_mode = Node.PROCESS_MODE_ALWAYS
	var env := {}
	for key in ["API_URL", "TOKEN", "USERNAME", "PLAYER_ID", "GAME_ID", "LAUNCH_OPTION", "LEADERBOARD"]:
		env[key] = OS.get_environment("SIDEQUEST_" + key)
	if env["TOKEN"].is_empty() and OS.has_feature("web"):
		env = _web_environment()
	_apply(env)


## Sets by hand what the station's environment variables normally provide: for
## tests, or for a platform that can't read them. [param settings] may hold
## [code]api_url[/code], [code]token[/code], [code]username[/code],
## [code]player_id[/code], [code]game_id[/code], [code]launch_option[/code]
## and [code]leaderboard[/code]; what it leaves out becomes empty.
func configure(settings: Dictionary) -> void:
	var env := {}
	for key in settings:
		env[str(key).to_upper()] = str(settings[key])
	_apply(env)
	_achieved.clear()


## Who and what the token is for ([code]game[/code], [code]player[/code],
## [code]test_mode[/code], [code]expires_at[/code]): a quick check that
## everything is set up.
func get_me() -> SideQuestResult:
	return await _request(HTTPClient.METHOD_GET, "/me")


## Every leaderboard of the game: [code]result.data[/code] is an [Array].
func get_leaderboards() -> SideQuestResult:
	var result := await _request(HTTPClient.METHOD_GET, "/leaderboards")
	if result.ok:
		result.data = result.data.get("leaderboards", [])
	return result


## One page of a leaderboard: [code]leaderboard[/code], [code]period[/code],
## [code]period_key[/code], [code]total[/code], [code]entries[/code] and
## [code]me[/code], the player's own entry wherever it ranks (or null).
## [br][br]
## [param period] is [code]day[/code], [code]month[/code], [code]year[/code]
## or [code]all[/code] (default: the leaderboard's first). [param limit] is 1
## to 100. [param leaderboard] defaults to the launch option's
## ([member leaderboard_id]). [param key] asks for an earlier day, month or
## year: [code]2026-12-16[/code], [code]2026-11[/code], [code]2025[/code].
func get_leaderboard(
	period := "", limit := 10, offset := 0, leaderboard := "", key := ""
) -> SideQuestResult:
	var id := leaderboard if not leaderboard.is_empty() else leaderboard_id
	if id.is_empty():
		return _no_leaderboard()
	var query := "?limit=%d" % limit
	if not period.is_empty():
		query += "&period=" + period.uri_encode()
	if not key.is_empty():
		query += "&key=" + key.uri_encode()
	if offset > 0:
		query += "&offset=%d" % offset
	return await _request(HTTPClient.METHOD_GET, "/leaderboards/%s%s" % [id.uri_encode(), query])


## Submits a score for the signed-in player. Only their best per ranking is
## kept, so send every score: [code]improved[/code] lists the rankings where
## this one is their new best, [code]best[/code] and [code]rank[/code] give
## that best and its place in each. A time is sent in milliseconds.
## [br][br]
## [param metadata] is anything JSON up to 1 KiB, kept with the player's best.
## [param leaderboard] defaults to the launch option's ([member leaderboard_id]).
## [param detail] is a short text about the run (the car, the character), shown
## in parentheses next to the score and cut to 64 characters.
func submit_score(
	score: float, metadata: Variant = null, leaderboard := "", detail := ""
) -> SideQuestResult:
	var id := leaderboard if not leaderboard.is_empty() else leaderboard_id
	if id.is_empty():
		return _no_leaderboard()
	if is_nan(score) or is_inf(score):
		return _local("score_refused", "The score must be a finite number.")
	var body := {"score": score}
	if score == floorf(score) and absf(score) < 9.0e15:
		body["score"] = int(score)
	if metadata != null:
		body["metadata"] = metadata
	if not detail.is_empty():
		body["detail"] = detail
	return await _request(
		HTTPClient.METHOD_POST, "/leaderboards/%s/scores" % id.uri_encode(), JSON.stringify(body)
	)


## The game's achievements with the player's [code]unlocked[/code],
## [code]unlocked_at[/code] and [code]progress[/code], secret ones included:
## [code]result.data[/code] is an [Array].
func get_achievements() -> SideQuestResult:
	var result := await _request(HTTPClient.METHOD_GET, "/achievements")
	if result.ok:
		result.data = result.data.get("achievements", [])
	return result


## Unlocks an achievement for the signed-in player. Call it whenever the
## condition is met: once the platform has it, repeating the call answers from
## memory without a request.
## [br][br]
## Pass [param notify] [code]false[/code] when the game shows its own
## "unlocked" message and the station's isn't wanted as well.
func unlock_achievement(achievement_id: String, notify := true) -> SideQuestResult:
	var known: Dictionary = _achieved.get(achievement_id, {})
	if known.get("unlocked", false):
		return _seen_again(known)
	return await _achievement(achievement_id, "unlock", {} if notify else {"notify": false})


## Reports progress towards an achievement with a goal: the total so far, not
## the increase. Reaching the goal unlocks it. A value that isn't higher than
## the last one sent is answered from memory without a request.
func set_achievement_progress(
	achievement_id: String, progress: int, notify := true
) -> SideQuestResult:
	if progress < 0:
		return _local("bad_request", "progress must be 0 or more.")
	var known: Dictionary = _achieved.get(achievement_id, {})
	if not known.is_empty() and (known.get("unlocked", false) or progress <= known.get("progress", 0)):
		return _seen_again(known)
	var body := {"progress": progress}
	if not notify:
		body["notify"] = false
	return await _achievement(achievement_id, "progress", body)


## Saves what is on screen to the signed-in player's gallery, like a
## screenshot taken with the controller's Share button. At most 10 a minute
## per player.
## [br][br]
## The frame is captured once it is drawn and encoded on a worker thread, so
## the game doesn't hitch. [param viewport] defaults to the main one;
## [param quality] is the JPEG quality, 0.0 to 1.0.
func take_screenshot(viewport: Viewport = null, quality := 0.9) -> SideQuestResult:
	if not available:
		return _unavailable()
	await RenderingServer.frame_post_draw
	var source := viewport if viewport != null else get_viewport()
	var texture: ViewportTexture = source.get_texture() if source != null else null
	var image: Image = texture.get_image() if texture != null else null
	if image == null or image.is_empty():
		return _local("not_an_image", "The viewport could not be captured.")
	return await upload_image(image, quality)


## Saves an [Image] to the player's gallery (a photo mode, a rendered card).
## It is encoded as JPEG on a worker thread.
func upload_image(image: Image, quality := 0.9) -> SideQuestResult:
	if not available:
		return _unavailable()
	if image == null or image.is_empty():
		return _local("not_an_image", "The image is empty.")
	var out: Array[PackedByteArray] = [PackedByteArray()]
	var encode := func() -> void:
		var copy: Image = image
		if copy.is_compressed():
			copy = image.duplicate()
			copy.decompress()
		out[0] = copy.save_jpg_to_buffer(clampf(quality, 0.01, 1.0))
	var task := WorkerThreadPool.add_task(encode, false, "SideQuest screenshot")
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	if out[0].is_empty():
		return _local("not_an_image", "The image could not be encoded.")
	return await upload_screenshot(out[0], "image/jpeg")


## Saves an encoded PNG, JPEG or WebP (up to 16 MiB) to the player's gallery.
func upload_screenshot(image_bytes: PackedByteArray, content_type := "") -> SideQuestResult:
	if content_type.is_empty():
		content_type = _sniff_content_type(image_bytes)
	# Never retried: a second attempt could save the picture twice.
	return await _request(HTTPClient.METHOD_POST, "/screenshots", image_bytes, content_type, 0)


## A score as SideQuest shows it: [code]12,345 pts[/code] for a number,
## [code]1:02.345[/code] for a time. Pass the leaderboard it belongs to.
func format_score(score: float, leaderboard: Dictionary) -> String:
	var decimals := clampi(int(leaderboard.get("decimals", 0)), 0, 3)
	if leaderboard.get("format", "number") == "time":
		var negative := "-" if score < 0.0 else ""
		var ms := absf(score)
		# Truncated, like a stopwatch: 59.9996 s never shows as 1:00.000.
		var units := int(ms / pow(10.0, 3 - decimals))
		var fraction := ""
		if decimals > 0:
			fraction = "." + str(units % int(pow(10.0, decimals))).pad_zeros(decimals)
		var total := int(ms / 1000.0)
		@warning_ignore("integer_division")
		var hours := total / 3600
		@warning_ignore("integer_division")
		var minutes := (total % 3600) / 60
		var seconds := str(total % 60).pad_zeros(2)
		if hours > 0:
			return "%s%d:%s:%s%s" % [negative, hours, str(minutes).pad_zeros(2), seconds, fraction]
		return "%s%d:%s%s" % [negative, minutes, seconds, fraction]
	var parts := ("%.*f" % [decimals, absf(score)]).split(".")
	var whole := parts[0]
	var grouped := ""
	for i in whole.length():
		if i > 0 and (whole.length() - i) % 3 == 0:
			grouped += ","
		grouped += whole[i]
	if decimals > 0:
		grouped += "." + parts[1]
	if score < 0.0:
		grouped = "-" + grouped
	var unit := str(leaderboard.get("unit", "")).strip_edges()
	return grouped if unit.is_empty() else "%s %s" % [grouped, unit]


func _apply(env: Dictionary) -> void:
	api_url = str(env.get("API_URL", "")).rstrip("/")
	_token = str(env.get("TOKEN", ""))
	player_name = str(env.get("USERNAME", ""))
	player_id = str(env.get("PLAYER_ID", ""))
	game_id = str(env.get("GAME_ID", ""))
	var option := str(env.get("LAUNCH_OPTION", ""))
	launch_option = int(option) if option.is_valid_int() else 0
	leaderboard_id = str(env.get("LEADERBOARD", ""))


# A web export can't read environment variables: the page that hosts it passes
# them in its URL, as sidequest_token=… in the fragment or the query string.
func _web_environment() -> Dictionary:
	var env := {}
	var href: Variant = JavaScriptBridge.eval("window.location.href", true)
	if typeof(href) != TYPE_STRING:
		return env
	var url := str(href).split("#", true, 1)
	var query := url[0].split("?", true, 1)
	var pairs := PackedStringArray()
	if query.size() == 2:
		pairs.append_array(query[1].split("&", false))
	if url.size() == 2:
		pairs.append_array(url[1].split("&", false))
	for part in pairs:
		var pair := part.split("=", true, 1)
		var variable := pair[0].to_upper()
		if pair.size() == 2 and variable.begins_with("SIDEQUEST_"):
			env[variable.trim_prefix("SIDEQUEST_")] = pair[1].uri_decode()
	return env


func _achievement(achievement_id: String, action: String, body: Dictionary) -> SideQuestResult:
	var result := await _request(
		HTTPClient.METHOD_POST,
		"/achievements/%s/%s" % [achievement_id.uri_encode(), action],
		JSON.stringify(body)
	)
	if result.ok:
		# A test token stores nothing, so there is nothing to remember.
		if result.data.get("stored", false):
			_achieved[achievement_id] = result.data
		if result.data.get("newly_unlocked", false):
			achievement_unlocked.emit(achievement_id, result)
	return result


func _seen_again(known: Dictionary) -> SideQuestResult:
	var data := known.duplicate()
	data["newly_unlocked"] = false
	return SideQuestResult.success(data)


func _unavailable() -> SideQuestResult:
	return SideQuestResult.failure(
		"unavailable", "No SideQuest token: the game was not started by a station."
	)


func _local(code: String, message: String) -> SideQuestResult:
	if not available:
		return _unavailable()
	var result := SideQuestResult.failure(code, message)
	request_failed.emit(result)
	return result


func _no_leaderboard() -> SideQuestResult:
	return _local(
		"no_leaderboard",
		"No leaderboard id given, and this launch option has none (SIDEQUEST_LEADERBOARD)."
	)


func _request(
	method: HTTPClient.Method,
	path: String,
	body: Variant = null,
	content_type := "application/json",
	max_retries := -1
) -> SideQuestResult:
	if not available:
		return _unavailable()
	if not is_inside_tree():
		return _local("unavailable", "The SideQuest node is not in the scene tree.")
	if max_retries < 0:
		max_retries = retries
	var headers := PackedStringArray([
		"Authorization: Bearer " + _token,
		"Accept: application/json",
		"User-Agent: sqb-gs-sdk-godot/" + _VERSION,
	])
	var payload := PackedByteArray()
	if body != null:
		headers.append("Content-Type: " + content_type)
		payload = body if body is PackedByteArray else str(body).to_utf8_buffer()
	var attempt := 0
	while true:
		var result := await _once(method, path, headers, payload)
		var transient := result.error_code in ["network", "timeout"] or result.status >= 500
		if result.ok or not transient or attempt >= max_retries:
			if not result.ok:
				request_failed.emit(result)
			return result
		# Real time, and while the game is paused.
		await get_tree().create_timer(0.4 * pow(3.0, attempt), true, false, true).timeout
		attempt += 1
	return null


func _once(
	method: HTTPClient.Method, path: String, headers: PackedStringArray, payload: PackedByteArray
) -> SideQuestResult:
	var http: HTTPRequest = _idle.pop_back() if not _idle.is_empty() else null
	if http == null:
		http = HTTPRequest.new()
		add_child(http)
	http.timeout = timeout
	var started := http.request_raw(api_url + path, headers, method, payload)
	if started != OK:
		_release(http)
		return SideQuestResult.failure("network", "The request could not be sent (%s)." % error_string(started))
	var answer: Array = await http.request_completed
	_release(http)
	var outcome: int = answer[0]
	var status: int = answer[1]
	var raw: PackedByteArray = answer[3]
	if outcome == HTTPRequest.RESULT_TIMEOUT:
		return SideQuestResult.failure("timeout", "No answer within %s s." % timeout)
	if outcome != HTTPRequest.RESULT_SUCCESS:
		return SideQuestResult.failure("network", "The request failed (HTTPRequest result %d)." % outcome)
	var json := JSON.new()
	var parsed: Variant = null
	if json.parse(raw.get_string_from_utf8()) == OK:
		parsed = json.data
	if status >= 200 and status < 300:
		if parsed is Dictionary:
			return SideQuestResult.success(_tidy(parsed))
		return SideQuestResult.failure("bad_response", "The answer was not what the SDK expects.", status)
	var info: Dictionary = parsed if parsed is Dictionary else {}
	var detail: Variant = info.get("data")
	var code := "http_%d" % status
	if detail is Dictionary and detail.get("code") is String:
		code = detail["code"]
	var message: Variant = info.get("statusMessage", info.get("message"))
	return SideQuestResult.failure(code, str(message) if message != null else "HTTP %d" % status, status)


func _release(http: HTTPRequest) -> void:
	if _idle.size() < _MAX_IDLE_REQUESTS:
		_idle.append(http)
	else:
		http.queue_free()


# JSON as GDScript likes it: snake_case keys, whole numbers as int. What the
# game sent as metadata comes back untouched.
func _tidy(value: Variant) -> Variant:
	match typeof(value):
		TYPE_FLOAT:
			return int(value) if value == floorf(value) and absf(value) < 9.0e15 else value
		TYPE_ARRAY:
			var list := []
			for item in value:
				list.append(_tidy(item))
			return list
		TYPE_DICTIONARY:
			var dict := {}
			for key in value:
				if key == "metadata":
					dict[key] = value[key]
				else:
					dict[str(key).to_snake_case()] = _tidy(value[key])
			return dict
	return value


func _sniff_content_type(bytes: PackedByteArray) -> String:
	if bytes.size() >= 12:
		if bytes[0] == 0xFF and bytes[1] == 0xD8 and bytes[2] == 0xFF:
			return "image/jpeg"
		if bytes[0] == 0x89 and bytes[1] == 0x50 and bytes[2] == 0x4E and bytes[3] == 0x47:
			return "image/png"
		if bytes.slice(0, 4).get_string_from_ascii() == "RIFF" and bytes.slice(8, 12).get_string_from_ascii() == "WEBP":
			return "image/webp"
	return "application/octet-stream"
