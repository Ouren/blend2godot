class_name CutsceneConfig
extends Resource

const _RES_SHADING_PROFILE = preload("res://Cutscenes/Runtime/Config/CutsceneShadingProfile.gd")
const _RES_ACTOR_CONFIG = preload("res://Cutscenes/Runtime/Config/CutsceneActorConfig.gd")
const _RES_CLIP_TRACK = preload("res://Cutscenes/Runtime/Config/CutsceneClipTrack.gd")
const _RES_AUDIO_CUE = preload("res://Cutscenes/Runtime/Config/CutsceneAudioCue.gd")
const _RES_MATERIAL_SWAP = preload("res://Cutscenes/Runtime/Config/CutsceneMaterialSwap.gd")
const _RES_PROP_OVERRIDE = preload("res://Cutscenes/Runtime/Config/CutscenePropOverride.gd")
const _RES_BONE_ATTACHMENT = preload("res://Cutscenes/Runtime/Config/CutsceneBoneAttachment.gd")
const _RES_CROWD_TRACK = preload("res://Cutscenes/Runtime/Config/CutsceneCrowdTrack.gd")
const _RES_EVENT = preload("res://Cutscenes/Runtime/Config/CutsceneEvent.gd")

@export var audio_cues: Array[CutsceneAudioCue] = []
@export var actor_configs: Array[CutsceneActorConfig] = []
@export var actor_clip_tracks: Array[CutsceneClipTrack] = []
@export var material_swaps: Array[CutsceneMaterialSwap] = []
@export var prop_material_overrides: Array[CutscenePropOverride] = []
@export var bone_attachments: Array[CutsceneBoneAttachment] = []
@export var crowd_tracks: Array[CutsceneCrowdTrack] = []
@export var events: Array[CutsceneEvent] = []
