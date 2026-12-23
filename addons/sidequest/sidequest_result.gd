class_name SideQuestResult
extends RefCounted
## The outcome of a SideQuest call: [member data] when [member ok], an error
## otherwise.

## Whether the call succeeded.
var ok := false
## The answer: a [Dictionary], or an [Array] for lists. Null on failure.
var data: Variant = null
## What went wrong: the API's code ([code]score_refused[/code],
## [code]no_player[/code], [code]not_found[/code], …) or one of the SDK's own:
## [code]unavailable[/code] (no token: not on a station),
## [code]network[/code], [code]timeout[/code], [code]bad_response[/code] (an
## answer that isn't the platform's), [code]no_leaderboard[/code].
## Empty on success.
var error_code := ""
## The same in words, for your logs.
var error_message := ""
## The HTTP status, or 0 when no answer came.
var status := 0


static func success(value: Variant) -> SideQuestResult:
	var result := SideQuestResult.new()
	result.ok = true
	result.data = value
	result.status = 200
	return result


static func failure(code: String, message: String, http_status := 0) -> SideQuestResult:
	var result := SideQuestResult.new()
	result.error_code = code
	result.error_message = message
	result.status = http_status
	return result


func _to_string() -> String:
	if ok:
		return "SideQuestResult(ok, %s)" % str(data)
	return "SideQuestResult(%s: %s)" % [error_code, error_message]
