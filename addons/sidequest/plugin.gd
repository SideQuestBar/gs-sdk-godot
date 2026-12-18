@tool
extends EditorPlugin

const AUTOLOAD := "SideQuest"


func _enable_plugin() -> void:
	add_autoload_singleton(AUTOLOAD, "res://addons/sidequest/sidequest.gd")


func _disable_plugin() -> void:
	remove_autoload_singleton(AUTOLOAD)
