class_name FireRain extends Node3D





func action(skill_context: SkillContext) -> void:
    # 播放施法动画 & 声音
    var skill: Skill = skill_context.skill
    var source_unit: BaseUnit = skill_context.source
    var target_unit: BaseUnit = skill_context.target


    var session_id: int = SOS.main.level_controller.session_id if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) else 0
    for wave in range(skill.wave):
        if not is_instance_valid(SystemUtil.skill_system) or not SystemUtil.skill_system._session_valid(session_id, source_unit):
            return

        CommonUtil.play_audio(source_unit, "消防(Fire)_爱给网_aigei_com", 0.5)

        # 初始数量
        var init_num: int = skill.init_num
        var target_position: Vector3 = skill_context.target_position

        var points = []
        var radius = skill.range

        while points.size() < init_num:
            var angle = randf() * TAU
            var distance = randf() * radius
            var new_point = target_position + Vector3(cos(angle) * distance, 0, sin(angle) * distance)
            points.append(new_point)
            

            # 释放
            var handler = InnerHandler.new(skill_context, session_id)
            add_child(handler)
            handler.vfx_handler(new_point)
    
        # for point in points:
        #     var handler = InnerHandler.new(skill_context)
        #     add_child(handler)
        #     handler.vfx_handler(point)

        if wave < skill.wave - 1:
            await CommonUtil.await_timer(skill.internal_time)



class InnerHandler extends Node3D:
    var skill_context: SkillContext
    var _session_id: int = 0

    func _init(skill_context: SkillContext, session_id: int = 0) -> void:
        self.skill_context = skill_context
        self._session_id = session_id

    func vfx_handler(point: Vector3) -> void:
        var vfx = SystemUtil.vfx_system.create_vfx("fireball_another", SystemUtil.vfx_system.VFX_TYPE.RUNNING)

        # vfx.rotate_x(90)
        
        if is_instance_valid(vfx):
            self.add_child(vfx)
            # 注意全局位置设置（必须在 add_child 生效之后）
            vfx.global_position = Vector3(point.x, 30, point.z)

            var tween: Tween = create_tween()
            tween.tween_property(vfx, "global_position", point, 0.75).set_ease(Tween.EASE_IN).set_trans(Tween.TRANS_QUAD)
            await tween.finished

        if not is_instance_valid(self) or not is_inside_tree() or not is_instance_valid(SystemUtil.skill_system) \
                or not SystemUtil.skill_system._session_valid(_session_id, skill_context.source) \
                or not is_instance_valid(skill_context.skill):
            if is_instance_valid(vfx):
                SystemUtil.vfx_system.recycle_vfx(vfx)
            queue_free()
            return

        var rts = preload("res://Scripts/controller/RTSController.gd")
        if rts:
            rts.add_trauma(0.18, point)

        SystemUtil.damage_system.skill_range_damage(skill_context.skill, skill_context.source, point, skill_context.skill.damage_range)
        CommonUtil.play_audio(skill_context.source, "火焰 爆炸 魔法 01_爱给网_aigei_com", 0.6)

        # 在地面生成 PBR 焦黑灼烧贴花与余烬
        var burn_decal_scene = preload("res://VFX/scorch/vfx_burn_decal.tscn")
        var burn_decal = burn_decal_scene.instantiate()
        if is_instance_valid(skill_context.source) and skill_context.source.get_parent():
            skill_context.source.get_parent().add_child(burn_decal)
            burn_decal.global_position = point

        if is_instance_valid(vfx):
            SystemUtil.vfx_system.recycle_vfx(vfx)

        var vfx_destory = SystemUtil.vfx_system.create_vfx("fireball_another", SystemUtil.vfx_system.VFX_TYPE.DESTORY)
        self.add_child(vfx_destory)

        vfx_destory.look_at(point)
        vfx_destory.rotate_z(90)
        vfx_destory.global_position = point 

        await CommonUtil.await_timer(1.0)

        if is_instance_valid(vfx_destory):
            SystemUtil.vfx_system.recycle_vfx(vfx_destory)
        queue_free()
