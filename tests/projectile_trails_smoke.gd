extends SceneTree

func _initialize() -> void:
 # This fixture has no CanvasItems.
 root.msaa_2d = Viewport.MSAA_DISABLED
 call_deferred("run")

func run() -> void:
 var paths = ["res://VFX/projectiles/asif20_kunai_knife/vfx_asif20_kunai_knife_running.tscn", "res://VFX/projectiles/black_bird/vfx_black_bird_running.tscn", "res://VFX/projectiles/electric/vfx_Electric_strike_running.tscn", "res://VFX/projectiles/fireball/vfx_fireball_running.tscn", "res://VFX/projectiles/fireball/vfx_Fire_ball_standar_running.tscn", "res://VFX/projectiles/fireball/vfx_Fire_strike_running.tscn", "res://VFX/projectiles/fireball_another/vfx_fireball_another_running.tscn", "res://VFX/projectiles/hammer/vfx_hammer_running.tscn", "res://VFX/projectiles/ice_prise/vfx_ice_prise_running.tscn", "res://VFX/projectiles/missile/vfx_missile_01_running.tscn", "res://VFX/projectiles/missile/vfx_missile_02_running.tscn", "res://VFX/projectiles/missile/vfx_missile_03_running.tscn", "res://VFX/projectiles/missile/vfx_missile_07_running.tscn", "res://VFX/projectiles/missile/vfx_missile_7_running.tscn", "res://VFX/projectiles/scream_ball/vfx_scream_ball_running.tscn", "res://VFX/projectiles/water/vfx_water_another_running.tscn", "res://VFX/projectiles/water/vfx_water_running.tscn"]
 var failures := 0
 var camera := Camera3D.new()
 root.add_child(camera)
 camera.position.z = 8.0
 for path in paths:
  var scene = load(path).instantiate()
  root.add_child(scene)
  var trails: Array = scene.find_children("*", "Trail3D", true, false)
  var expected := 2 if "/ice_prise/" in path or "/scream_ball/" in path else 1
  if trails.size() != expected or not scene.find_child("RibbonTrail", true, false) is Trail3D:
   failures += 1
   push_error("Missing native trail: " + path)
  for trail: Trail3D in trails:
   if (not trail.emitting or trail.width_curve == null or not trail.material is ShaderMaterial
     or trail.material_mode != LineBase3D.MATERIAL_MODE_CUSTOM or trail.mesh_alignment != LineBase3D.MESH_ALIGNMENT_BILLBOARD):
    failures += 1
    push_error("Invalid trail material or alignment: " + path)
  for i in range(20):
   scene.position += Vector3(0.1, 0.02, 0.03)
   await process_frame
  for trail: Trail3D in trails:
   trail.emitting = false
   trail.clear()
  scene.position = Vector3(-3, 0, 0)
  for trail: Trail3D in trails:
   trail.emitting = true
  await process_frame
  scene.queue_free()
  await process_frame
 var wave = load("res://VFX/scream_wave/vfx_scream_wave_dota2_running.tscn").instantiate()
 for key in ["WingletLeft", "WingletRight"]:
  var wing = wave.get_node(key)
  if not wing is Trail3D or wing.emitting:
   failures += 1
   push_error("Unexpected wing state: " + key)
 wave.free()
 await create_timer(0.3).timeout
 if failures == 0:
  print("PROJECTILE_TRAILS_OK")
 quit(failures)
