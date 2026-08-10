# -*- coding: utf-8 -*-
# trim_corners_to_roof.rb — 코너 지붕 트림 (지시서 v1)
# ---------------------------------------------------------------------------
# 8개 코너 컴포넌트의 윗부분만 박공 경사면으로 잘라낸다. x·y 배치는 안 건드림.
#   지붕: 용마루 x=-1078.448, z=4100.415, 물매 35°.  z_지붕(x)=4100.415-|x+1078.448|*tan35
#   절단도구: 벽범위 ±50mm(boolean 여유), "지붕보다 위" 부피 통짜 → trim(도구는 재사용)
#
# 전제: 코너가 이미 배치됨(place_corners_v5.rb=CORNER_... 또는 v8=c-...). 배치는 트림 전후 동일.
# 실행: load '.../trim_corners_to_roof.rb' ; TrimRoof.run
# 되돌리기: Edit > Undo "코너 지붕 트림".
# ---------------------------------------------------------------------------
module TrimRoof
  RIDGE_X = -1078.448
  RIDGE_Z = 4100.415
  PITCH_DEG = 35.0
  # 벽 범위 ±50mm (지시서 2장)
  XMIN = -3128.448; XMAX = 971.552
  YMIN = -114.066;  YMAX = 6985.934
  TOP_Z = 20000.0            # 지붕보다 충분히 위
  TOOL_NAME = "ROOF_CUT_TOOL"

  module_function

  def tan_pitch; Math.tan(PITCH_DEG * Math::PI / 180.0); end
  def z_roof(x); RIDGE_Z - (x - RIDGE_X).abs * tan_pitch; end

  # 지시서 3장: "지붕보다 위" 통짜 솔리드
  def build_tool(ents)
    t = tan_pitch
    xz = [
      [XMIN,     z_roof(XMIN)],
      [RIDGE_X,  RIDGE_Z],
      [XMAX,     z_roof(XMAX)],
      [XMAX,     TOP_Z],
      [XMIN,     TOP_Z],
    ]
    g = ents.add_group
    face = g.entities.add_face(xz.map{|x,z| Geom::Point3d.new(x.mm, YMIN.mm, z.mm)})
    raise "지붕도구 면 실패" unless face
    # +Y 방향으로 (YMAX-YMIN) pushpull
    face.reverse! if face.normal.y < 0
    face.pushpull((YMAX - YMIN).mm)
    inst = g.to_component; inst.definition.name = TOOL_NAME
    inst
  end

  def corner?(inst)
    return false unless inst.is_a?(Sketchup::ComponentInstance)
    names = [inst.definition.name.to_s, inst.name.to_s]
    # c-001-002 / c-001-#9 / CORNER_001_002 등 코너 이름 느슨 매칭
    names.any?{|nm| nm =~ /CORNER/i || nm =~ /\Ac[-_]\d/i }
  end

  # 모델 구조 덤프(진단용): 인스턴스 이름/정의이름, 그룹 이름 재귀
  def dump_model(ents, depth=0, acc=[])
    return acc if depth > 4
    ents.each do |e|
      if e.is_a?(Sketchup::ComponentInstance)
        acc << "#{'  '*depth}[COMP] def=#{e.definition.name.inspect} inst=#{e.name.inspect}"
        dump_model(e.definition.entities, depth+1, acc)
      elsif e.is_a?(Sketchup::Group)
        acc << "#{'  '*depth}[GROUP] name=#{e.name.inspect}"
        dump_model(e.entities, depth+1, acc)
      end
    end
    acc
  end

  # 코너 인스턴스를 모델 루트로 노출(래퍼 그룹 explode) 후 수집
  #   trim은 도구·대상이 같은 컨텍스트(루트)에 있어야 하므로 래퍼를 푼다.
  def collect_corners(model)
    ents = model.entities
    # 1) 상위 래퍼(BOS_CORNERS*) 풀기 → per-corner 그룹이 루트로
    ents.grep(Sketchup::Group).select{|g| g.name.to_s =~ /\ABOS_CORNERS/}.each{|g| g.explode}
    # 2) v8 per-corner 래퍼 그룹(c-###-###, 내부에 코너 컴포넌트) 풀기 → 코너 컴포넌트가 루트로
    ents.grep(Sketchup::Group).select{|g|
      g.name.to_s =~ /\Ac-\d+-\d+\z/ && g.entities.grep(Sketchup::ComponentInstance).any?{|c| corner?(c)}
    }.each{|g| g.explode}
    # 3) 루트의 코너 컴포넌트 수집 (v5=CORNER_*, v8=c-###-###)
    ents.grep(Sketchup::ComponentInstance).select{|c| corner?(c)}
  end

  def run
    model = Sketchup.active_model
    model.start_operation("코너 지붕 트림", true)
    # 이전 도구 제거
    model.entities.grep(Sketchup::ComponentInstance).select{|c| c.definition.name==TOOL_NAME}.each{|c| c.erase!}

    corners = collect_corners(model)
    if corners.empty?
      puts "── 코너 못 찾음. 모델 구조 덤프 ──"
      puts dump_model(model.entities).first(40).join("\n")
      puts "──────────────────────────"
      raise "코너 컴포넌트를 못 찾음 — 위 덤프에서 코너 이름 확인 필요"
    end

    tool = build_tool(model.entities)
    trimmed = 0; failed = []
    corners.each do |c|
      nm = c.definition.name
      begin
        res = tool.trim(c)            # 도구는 유지, 코너에서 겹치는 윗부분 제거
        if res
          res.name = nm rescue nil
          res.to_component.definition.name = nm if res.is_a?(Sketchup::Group)  # 그룹으로 남으면 컴포넌트화
          trimmed += 1
        else
          failed << nm
        end
      rescue StandardError => e
        failed << "#{nm}(#{e.message})"
      end
    end

    tool.erase!                        # 도구는 최종 모델에 안 남김
    model.commit_operation
    model.active_view.zoom_extents

    puts "─"*56
    puts "코너 #{corners.size}개 중 트림 성공 #{trimmed}개 (도구 #{TOOL_NAME} 삭제됨)"
    puts "실패: #{failed.empty? ? '없음' : failed.join(', ')}" unless failed.empty?
    puts "지붕식 z=4100.415-|x+1078.448|*tan35 (처마 z=2700) · x·y 배치 불변 · 높이만 절단"
    puts "─"*56
    trimmed
  rescue StandardError => e
    model.abort_operation rescue nil
    puts "실패: #{e.message}"; puts e.backtrace.first(6); raise
  end
end
