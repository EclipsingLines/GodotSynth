@tool
extends EditorResourcePreviewGenerator
# The waveform thumbnails of saved sounds in the FileSystem dock and the inspector.
# The editor calls this on its preview thread, so what is rendered is a fresh load
# or a copy. Making the copy reads the resource the inspector may be editing.

const Thumbnail := preload("sound_thumbnail.gd")


func _handles(type: String) -> bool:
	return Thumbnail.handles(type)


func _generate_from_path(path: String, size: Vector2i, _metadata: Dictionary) -> Texture2D:
	return _texture(Thumbnail.fresh(path), size)


func _generate(resource: Resource, size: Vector2i, _metadata: Dictionary) -> Texture2D:
	return _texture(Thumbnail.copy_of(resource), size)


# Null leaves the class icon.
func _texture(config: SynthConfiguration, size: Vector2i) -> Texture2D:
	var image := Thumbnail.make(config, size)
	return ImageTexture.create_from_image(image) if image != null else null


# The list icon is the thumbnail made smaller: no second render.
func _generate_small_preview_automatically() -> bool:
	return true
