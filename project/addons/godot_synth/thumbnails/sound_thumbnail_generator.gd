@tool
extends EditorResourcePreviewGenerator
# The waveform thumbnails of saved sounds in the FileSystem dock and the inspector.
# The editor calls this on its preview thread, so it only ever renders a copy.

const Thumbnail := preload("sound_thumbnail.gd")


func _handles(type: String) -> bool:
	return ClassDB.class_exists(type) and ClassDB.is_parent_class(type, "SynthConfiguration")


func _generate_from_path(path: String, size: Vector2i, _metadata: Dictionary) -> Texture2D:
	# A fresh load, not the object the inspector may be editing.
	var config := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as SynthConfiguration
	return _texture(config, size)


func _generate(resource: Resource, size: Vector2i, _metadata: Dictionary) -> Texture2D:
	var config := resource as SynthConfiguration
	if config == null:
		return null
	return _texture(config.duplicate(true) as SynthConfiguration, size)


# Null leaves the class icon.
func _texture(config: SynthConfiguration, size: Vector2i) -> Texture2D:
	var image := Thumbnail.make(config, size)
	return ImageTexture.create_from_image(image) if image != null else null


func _can_generate_small_preview() -> bool:
	return true


func _generate_small_preview_automatically() -> bool:
	return true
