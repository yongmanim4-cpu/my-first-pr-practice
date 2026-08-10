# -*- coding: utf-8 -*-
# place_corners_v4.rb — 코너 배치 (인수인계 지시서 v2, 2026-07-28)
# ---------------------------------------------------------------------------
# v2 변경점:
#   1. 코너 1개 = 컴포넌트 1개 (다리 a·b를 같은 그룹에서 만들어 하나의 부품으로)
#   2. 지붕 트림 없음 → 높이 평평하게 7000mm (pushpull). boolean 없음.
#   3. 회전(rotate)·반전(mirror) 연산 없음 → 2.4 선형결합 공식으로 세계좌표 직접 계산.
#      (같은 코너 안에서도 다리마다 반전 여부가 달라, 통짜+회전 접근은 애초에 불가능)
#
# xy 공식(2.4)은 corner_oracle.json 130정점과 오차 0으로 검증 완료.
#
# 실행(SketchUp Ruby Console):
#   load '/Users/im-yongman/Desktop/클로드코드/place_corners_v4.rb'
#   BOS_Corners4.run('/Users/im-yongman/Downloads/BOS_scaffold/04_프로젝트/test_01_sketchup/standard_objects.json')
#
# 되돌리기: Edit > Undo "코너 배치 v4". 반복 실행 안전.
# ---------------------------------------------------------------------------
require 'json'

module BOS_Corners4
  TOP_GROUP = "BOS_CORNERS_V4"
  Z_HEIGHT_MM = 7000.0        # 2.5: 평평한 높이 (지붕 트림 없음)
  COORD_EPS = 1.0

  # 2.3 라이브러리 형상 (도면 절대값 u,v). 손대지 않음.
  OUT_TMPL = [[208,208],[586,208],[586,106],[575,106],[561,118],[548,118],[548,0],
              [0,0],[0,548],[117,548],[117,561],[106,575],[106,586],[208,586]].freeze
  IN_TMPL  = [[0,585],[0,0],[585.96,0],[585.96,102],[574.96,102],[560.96,90],[547.96,90],
              [547.96,208],[208,208],[208,548.29],[91,548],[91,561],[102,575],[102,586],[0,586]].freeze

  module_function

  def v_sub(a,b); [a[0]-b[0], a[1]-b[1]]; end
  def v_dot(a,b); a[0]*b[0]+a[1]*b[1]; end
  def v_norm(v); l=Math.hypot(v[0],v[1]); raise "zero-length wall" if l<1e-9; [v[0]/l, v[1]/l]; end

  # 2.3 다리 분할: origin(0,0)·hub(u==v>0) 두 호, 첫 내부점 v>=u면 leg_a
  def split_legs(tmpl)
    n = tmpl.length
    oi = tmpl.index { |u,v| u==0 && v==0 }
    hi = tmpl.index { |u,v| u==v && u>0 }
    arc = lambda { |s,e| r=[]; i=s; loop { r<<i; break if i==e; i=(i+1)%n }; r }
    legs = {}
    [arc.call(oi,hi), arc.call(hi,oi)].each do |idxs|
      p = tmpl[idxs[1]]
      legs[p[1] >= p[0] ? :a : :b] = idxs
    end
    raise "leg 분류 충돌" unless legs.size == 2
    legs
  end

  # 2.4 세계좌표 — 회전·반전 없음
  def world_a(u,v,inv,ua,na); [inv[0] + (-v)*ua[0] + u*na[0], inv[1] + (-v)*ua[1] + u*na[1]]; end
  def world_b(u,v,inv,ub,nb); [inv[0] + u*ub[0] + v*nb[0], inv[1] + u*ub[1] + v*nb[1]]; end

  def load_walls(path)
    d = JSON.parse(File.read(path))
    objs = d.is_a?(Hash) ? (d["objects"] || d.values.find { |v| v.is_a?(Array) }) : d
    objs.select { |o| o["object_id"].to_s.start_with?("wall.auto") }
  end

  def pair_corners(walls)
    corners = []
    walls.each do |wa|
      endpt = wa["local_coords"][1]
      wb = walls.find { |w| !w.equal?(wa) &&
             Math.hypot(w["local_coords"][0][0]-endpt[0], w["local_coords"][0][1]-endpt[1]) <= COORD_EPS }
      next unless wb
      ct = wa["corner_ends"]["right"]
      raise "코너 타입 불일치 #{wa['object_id']}" unless ct == wb["corner_ends"]["left"]
      corners << [wa, wb, ct]
    end
    corners
  end

  # 평평한 다리 면 하나 → pushpull 7000 (같은 그룹 entities 안에서)
  def build_leg(ents, xy_pts)
    face = ents.add_face(xy_pts.map { |x,y| Geom::Point3d.new(x.mm, y.mm, 0) })
    raise "면 생성 실패" unless face
    face.reverse! if face.normal.z < 0    # 항상 +Z로 세움
    face.pushpull(Z_HEIGHT_MM.mm)
    face
  end

  def run(json_path)
    model = Sketchup.active_model
    walls = load_walls(json_path)
    corners = pair_corners(walls)

    model.start_operation("코너 배치 v4", true)
    old = model.entities.grep(Sketchup::Group).select { |g| g.name == TOP_GROUP }
    model.entities.erase_entities(old) unless old.empty?
    top_grp = model.entities.add_group; top_grp.name = TOP_GROUP

    made = 0
    corners.each do |wa, wb, ct|
      tmpl = ct == "outcorner" ? OUT_TMPL : IN_TMPL

      # 2.2 방향/기준점 (회전 무관)
      ua = v_norm(v_sub(wa["local_coords"][1], wa["local_coords"][0]))
      ub = v_norm(v_sub(wb["local_coords"][1], wb["local_coords"][0]))
      na = wa["outward_normal_xy"]; nb = wb["outward_normal_xy"]
      raise "직각 아님 #{wa['object_id']}" if (v_dot(na,ub).abs-1).abs > 1e-3 || (v_dot(nb,ua).abs-1).abs > 1e-3
      ta = wa.dig("dimensions_mm","thickness").to_f; tb = wb.dig("dimensions_mm","thickness").to_f
      ov = wa["local_coords"][1]
      inv = [ov[0]-na[0]*ta-nb[0]*tb, ov[1]-na[1]*ta-nb[1]*tb]

      legs = split_legs(tmpl)
      pid = "c-#{wa['object_id'][-3,3]}-#{wb['object_id'][-3,3]}"

      # 2.6 코너 1개 = 그룹 1개 (다리 a·b 둘 다 이 안에서)
      corner_grp = top_grp.entities.add_group
      [:a, :b].each do |ln|
        xy = legs[ln].map do |ti|
          u,v = tmpl[ti]
          ln == :a ? world_a(u,v,inv,ua,na) : world_b(u,v,inv,ub,nb)
        end
        build_leg(corner_grp.entities, xy)
      end
      corner_grp.name = pid
      inst = corner_grp.to_component
      inst.definition.name = pid   # 코너 1개 = 컴포넌트 1개
      made += 1
    end

    model.commit_operation
    model.active_view.zoom_extents
    puts "─"*56
    puts "코너 #{made}개 = 컴포넌트 #{made}개 배치 완료 (다리별로 안 쪼갬) → 그룹 '#{TOP_GROUP}'"
    puts "회전·반전·boolean 미사용 · 높이 #{Z_HEIGHT_MM.to_i}mm 평평 · 되돌리기: Edit > Undo '코너 배치 v4'"
    puts "─"*56
    made
  rescue StandardError => e
    model.abort_operation rescue nil
    puts "실패: #{e.message}"; puts e.backtrace.first(5)
    raise
  end
end
