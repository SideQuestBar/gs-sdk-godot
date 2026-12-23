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
# A picture takes longer to send than the rest.
const _UPLOAD_TIMEOUT := 60.0
# How long an achievement the platform refused isn't asked about again.
const _REFUSED_MSEC := 60_000

## Seconds before an attempt is given up. A screenshot has a minute.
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
# What the platform answered about each achievement and what is on its way, so
# that calls made every frame don't become a request every frame.
var _achieved := {}
var _refused := {}
var _reports := {}


# A request about one achievement that is on its way.
class _Report:
	signal answered(result: SideQuestResult)
	# The progress it brings: INF for an unlock.
	var progress := 0.0
	# The most that calls made since then asked for.
	var highest := 0.0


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
## and [code]leaderboard[/code]; what it leaves out becomes empty, or comes from
## the token when that says it (the player, the game's id).
func configure(settings: Dictionary) -> void:
	var env := {}
	for key in settings:
		env[str(key).to_upper()] = str(settings[key])
	_apply(env)
	_achieved.clear()
	_refused.clear()
	_reports.clear()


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
## condition is met, every frame if that is simplest: it is sent once, then
## answered from memory.
## [br][br]
## Pass [param notify] [code]false[/code] when the game shows its own
## "unlocked" message and the station's isn't wanted as well.
func unlock_achievement(achievement_id: String, notify := true) -> SideQuestResult:
	return await _report(achievement_id, INF, notify)


## Reports progress towards an achievement with a goal: the total so far, not
## the increase. Reaching the goal unlocks it. Call it as often as you like: a
## value that isn't higher than the last one is answered from memory.
func set_achievement_progress(
	achievement_id: String, progress: int, notify := true
) -> SideQuestResult:
	if progress < 0:
		return _local("bad_request", "progress must be 0 or more.")
	return await _report(achievement_id, progress, notify)


## Saves what is on screen to the signed-in player's gallery, like a
## screenshot taken with the controller's Share button. At most 10 a minute
## per player.
## [br][br]
## This frame is captured once it is drawn, then encoded on a worker thread, so
## the game doesn't hitch. [param viewport] defaults to the main one;
## [param quality] is the JPEG quality, 0.0 to 1.0.
func take_screenshot(viewport: Viewport = null, quality := 0.9) -> SideQuestResult:
	if not available:
		return _unavailable()
	if DisplayServer.get_name() == "headless":
		return _local("not_an_image", "Nothing is drawn in headless mode.")
	var source := viewport if viewport != null else get_viewport()
	var linear := source.use_hdr_2d
	var captured: Array[Image] = [null]
	var capture := func() -> void: captured[0] = source.get_texture().get_image()
	RenderingServer.frame_post_draw.connect(capture, CONNECT_ONE_SHOT)
	for i in 2:
		await get_tree().process_frame
	if RenderingServer.frame_post_draw.is_connected(capture):
		# No frame was drawn: the window is hidden, or nothing changes in
		# low-processor mode. The last one is still there.
		RenderingServer.frame_post_draw.disconnect(capture)
		capture.call()
	if captured[0] == null or captured[0].is_empty():
		return _local("not_an_image", "The viewport could not be captured.")
	return await _encode_and_upload(captured[0], quality, linear)


## Saves an [Image] to the player's gallery (a photo mode, a rendered card).
## It is encoded as JPEG on a worker thread.
func upload_image(image: Image, quality := 0.9) -> SideQuestResult:
	if not available:
		return _unavailable()
	if image == null or image.is_empty():
		return _local("not_an_image", "The image is empty.")
	# A copy, which costs nothing until one of them changes: the game may go on
	# drawing in its own.
	return await _encode_and_upload(image.duplicate(), quality, false)


## Saves an encoded PNG, JPEG or WebP (up to 16 MiB) to the player's gallery.
func upload_screenshot(image_bytes: PackedByteArray, content_type := "") -> SideQuestResult:
	if image_bytes.is_empty():
		return _local("not_an_image", "The image is empty.")
	if content_type.is_empty():
		content_type = _sniff_content_type(image_bytes)
	return await _request(HTTPClient.METHOD_POST, "/screenshots", image_bytes, content_type)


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
	var digits := absf(score) * pow(10.0, decimals)
	if digits != floorf(digits):
		# Half up, like the website; "%.0f" makes 2.5 a 2. The nudge is for 1.005,
		# which times 100 is 100.49999999999999.
		digits = floorf(digits * (1.0 + 1e-15) + 0.5)
	var text := ("%.0f" % digits).pad_zeros(decimals + 1)
	var whole := text.left(text.length() - decimals)
	var grouped := ""
	for i in whole.length():
		if i > 0 and (whole.length() - i) % 3 == 0:
			grouped += ","
		grouped += whole[i]
	if decimals > 0:
		grouped += "." + text.right(decimals)
	if score < 0.0:
		grouped = "-" + grouped
	var unit := str(leaderboard.get("unit", "")).strip_edges()
	return grouped if unit.is_empty() else "%s %s" % [grouped, unit]


func _apply(env: Dictionary) -> void:
	api_url = str(env.get("API_URL", "")).rstrip("/")
	_token = str(env.get("TOKEN", ""))
	var claims := _read_token(_token)
	player_name = _first(env.get("USERNAME"), claims.get("name"))
	player_id = _first(env.get("PLAYER_ID"), claims.get("sub"))
	game_id = _first(env.get("GAME_ID"), claims.get("game"))
	var option := str(env.get("LAUNCH_OPTION", ""))
	launch_option = int(option) if option.is_valid_int() else 0
	leaderboard_id = str(env.get("LEADERBOARD", ""))


func _first(value: Variant, otherwise: Variant) -> String:
	if value != null and str(value) != "":
		return str(value)
	return "" if otherwise == null else str(otherwise)


# Who the token says it is for, to fill in the variables that aren't set: a
# test token comes without the player's id. Empty when it can't be read;
# whether it is valid is for the platform to say.
func _read_token(token: String) -> Dictionary:
	var parts := token.split(".")
	if parts.size() != 3:
		return {}
	var payload := parts[1].replace("-", "+").replace("_", "/")
	while payload.length() % 4 != 0:
		payload += "="
	var json := JSON.new()
	if json.parse(Marshalls.base64_to_utf8(payload)) == OK and json.data is Dictionary:
		return json.data
	return {}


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


# There is never more than one request per achievement on its way. Calls that
# ask for no more than it does share its answer; the others wait for it, and
# then go out as one, with the highest progress.
func _report(id: String, progress: float, notify: bool) -> SideQuestResult:
	if not available:
		return _unavailable()
	var known: Dictionary = _achieved.get(id, {})
	if known.get("unlocked", false) or progress <= known.get("progress", -1):
		return SideQuestResult.success(known.duplicate())
	var path := "/achievements/%s/%s" % [id.uri_encode(), "unlock" if is_inf(progress) else "progress"]
	if Time.get_ticks_msec() < _refused.get(path, [0])[0]:
		var refused: SideQuestResult = _refused[path][1]
		return SideQuestResult.failure(refused.error_code, refused.error_message, refused.status)

	var current: _Report = _reports.get(id)
	if current != null:
		if progress > current.progress:
			current.highest = maxf(current.highest, progress)
			await current.answered
			return await _report(id, current.highest, notify)
		var shared: SideQuestResult = await current.answered
		if not shared.ok:
			return shared
		var data: Dictionary = shared.data.duplicate()
		data["newly_unlocked"] = false
		return SideQuestResult.success(data)

	current = _Report.new()
	current.progress = progress
	_reports[id] = current
	var body := {}
	if not is_inf(progress):
		body["progress"] = int(progress)
	if not notify:
		body["notify"] = false
	var result := await _request(HTTPClient.METHOD_POST, path, JSON.stringify(body))
	if _reports.get(id) == current:  # else configure() was called meanwhile
		_reports.erase(id)
		if result.ok:
			_achieved[id] = result.data.duplicate()
			_achieved[id]["newly_unlocked"] = false
		elif result.status >= 400 and result.status < 500 and not result.error_code.begins_with("http_"):
			# The API's own refusal, not a proxy's: asking again would change nothing.
			_refused[path] = [Time.get_ticks_msec() + _REFUSED_MSEC, result]
	current.answered.emit(result)
	if result.ok and result.data.get("newly_unlocked", false):
		achievement_unlocked.emit(id, result)
	return result


func _encode_and_upload(image: Image, quality: float, linear: bool) -> SideQuestResult:
	var out: Array[PackedByteArray] = [PackedByteArray()]
	var encode := func() -> void:
		if image.is_compressed():
			image.decompress()
		# An HDR viewport holds linear colours, which would come out too dark.
		# Godot can convert them since 4.4.
		if linear and image.has_method("linear_to_srgb"):
			image.convert(Image.FORMAT_RGBA8)
			image.call("linear_to_srgb")
		out[0] = image.save_jpg_to_buffer(clampf(quality, 0.01, 1.0))
	var task := WorkerThreadPool.add_task(encode, false, "SideQuest screenshot")
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	if out[0].is_empty():
		return _local("not_an_image", "The image could not be encoded.")
	return await upload_screenshot(out[0], "image/jpeg")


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
	content_type := "application/json"
) -> SideQuestResult:
	if not available:
		return _unavailable()
	if not is_inside_tree():
		return _local("unavailable", "The SideQuest node is not in the scene tree.")
	var is_upload := body is PackedByteArray
	var headers := PackedStringArray(["Authorization: Bearer " + _token, "Accept: application/json"])
	if not OS.has_feature("web"):  # a browser sends its own, and refuses the request over ours
		headers.append("User-Agent: sqb-gs-sdk-godot/" + _VERSION)
	var payload := PackedByteArray()
	if body != null:
		headers.append("Content-Type: " + content_type)
		payload = body if is_upload else str(body).to_utf8_buffer()
	# A screenshot is never retried: a second attempt could save it twice.
	var max_retries := 0 if is_upload else retries
	var seconds := maxf(timeout, _UPLOAD_TIMEOUT) if is_upload else timeout
	var attempt := 0
	while true:
		var result := await _once(method, path, headers, payload, seconds)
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
	method: HTTPClient.Method,
	path: String,
	headers: PackedStringArray,
	payload: PackedByteArray,
	seconds: float
) -> SideQuestResult:
	var http: HTTPRequest = _idle.pop_back() if not _idle.is_empty() else null
	if http == null:
		http = HTTPRequest.new()
		add_child(http)
	http.timeout = seconds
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
		return SideQuestResult.failure("timeout", "No answer within %s s." % seconds)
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
