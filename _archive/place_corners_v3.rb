# -*- coding: utf-8 -*-
# place_corners_v3.rb — 코너 배치·트림 (인수인계 지시서 v1 구현, corner_engine.py v1.40.3 등가)
# ---------------------------------------------------------------------------
# 검증: 이 알고리즘(3.1~3.6)은 corner_oracle.json 8코너/130정점과 xy 0.0mm, z 2e-6mm 일치 확인됨.
#   - 회전각/반전(mirror) 판정 코드 없음 → 3.5 선형결합 공식만 사용 (지시서 6장 실패#1 회피)
#   - SketchUp boolean subtract 미사용 → 3.6 정점별 z로 처음부터 잘린 형태 생성 (실패#2 회피)
#   - leg_a / leg_b 독립 솔리드, 안쪽 꼭짓점에서 자동 맞물림 (실패#3 회피)
#
# 실행(SketchUp Ruby Console):
#   load '/Users/im-yongman/Desktop/클로드코드/place_corners_v3.rb'
#   BOS_Corners.run('/Users/im-yongman/Downloads/BOS_scaffold/04_프로젝트/test_01_sketchup/standard_objects.json')
#
# 되돌리기: Edit > Undo "코너 배치 v3". 반복 실행 안전(이전 배치 자동 삭제).
# ---------------------------------------------------------------------------
require 'json'

module BOS_Corners
  TOP_GROUP = "BOS_CORNERS_V3"
  MARGIN_MM = 50.0            # 3.6: 코너가 벽면보다 돌출 제작되므로 지붕선보다 여유
  COORD_EPS = 1.0            # 코너 페어링/직각 허용오차
  REACH = { "outcorner" => 586.0, "incorner" => 378.0 }.freeze

  # 2장: 원본 CAD(코너 상세.dxf) 절대값 템플릿 (u,v). 손대지 않음.
  OUT_TMPL = [[208,208],[586,208],[586,106],[575,106],[561,118],[548,118],[548,0],
              [0,0],[0,548],[117,548],[117,561],[106,575],[106,586],[208,586]].freeze
  IN_TMPL  = [[0,585],[0,0],[585.96,0],[585.96,102],[574.96,102],[560.96,90],[547.96,90],
              [547.96,208],[208,208],[208,548.29],[91,548],[91,561],[102,575],[102,586],[0,586]].freeze

  module_function

  def v_sub(a,b); [a[0]-b[0], a[1]-b[1]]; end
  def v_dot(a,b); a[0]*b[0]+a[1]*b[1]; end
  def v_norm(v); l=Math.hypot(v[0],v[1]); raise "zero-length wall" if l<1e-9; [v[0]/l, v[1]/l]; end

  # 3.6: 벽 위치(왼쪽끝 기준 x)에서 지붕 내부면 높이. gable 없으면 flat.
  def roofline_z_at(x, gable, length, flat)
    return flat if gable.nil? || length.nil?
    rx = gable["ridge_local_x_mm"]; ez = gable["eave_z_mm"].to_f; rz = gable["ridge_z_mm"].to_f
    t = if x <= rx then (rx <= 1e-9 ? 1.0 : x / rx)
        else span = length - rx; (span <= 1e-9 ? 1.0 : (length - x) / span) end
    t = [0.0, [1.0, t].min].max
    ez + t * (rz - ez)
  end

  # 3.4: 템플릿을 origin(0,0)·hub(u==v>0) 공유점 기준 두 호로 분할, 첫 내부점 v>=u면 leg_a.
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

  # 3.5: 다리 점(u,v) → 세계좌표 xy. 회전/반전 없음.
  def world_a(u,v,inv,ua,na); [inv[0] + (-v)*ua[0] + u*na[0], inv[1] + (-v)*ua[1] + u*na[1]]; end
  def world_b(u,v,inv,ub,nb); [inv[0] + u*ub[0] + v*nb[0], inv[1] + u*ub[1] + v*nb[1]]; end

  # standard_objects.json → 벽 리스트
  def load_walls(path)
    d = JSON.parse(File.read(path))
    objs = d.is_a?(Hash) ? (d["objects"] || d.values.find { |v| v.is_a?(Array) }) : d
    objs.select { |o| o["object_id"].to_s.start_with?("wall.auto") }
  end

  # 코너 페어링: wall_a.coords[1] ≈ wall_b.coords[0]
  def pair_corners(walls)
    corners = []
    walls.each do |wa|
      endpt = wa["local_coords"][1]
      wb = walls.find { |w| w.equal?(wa) ? false :
             Math.hypot(w["local_coords"][0][0]-endpt[0], w["local_coords"][0][1]-endpt[1]) <= COORD_EPS }
      next unless wb
      ct = wa["corner_ends"]["right"]
      raise "코너 타입 불일치: #{wa['object_id']}.right=#{ct} vs #{wb['object_id']}.left=#{wb['corner_ends']['left']}" \
        unless ct == wb["corner_ends"]["left"]
      corners << [wa, wb, ct]
    end
    corners
  end

  # 다리 하나를 정점별 z로 솔리드 생성(바닥 z=0, 윗면 기울어진 평면). boolean 없음.
  def build_leg(ents, xy_pts, z_top, name)
    grp = ents.add_group
    grp.name = name
    bottom = xy_pts.map { |x,y| Geom::Point3d.new(x.mm, y.mm, 0) }
    top    = xy_pts.each_with_index.map { |(x,y),i| Geom::Point3d.new(x.mm, y.mm, z_top[i].mm) }
    ge = grp.entities
    ge.add_face(bottom)
    ge.add_face(top)
    n = xy_pts.length
    n.times do |i|
      j = (i+1) % n
      ge.add_face(bottom[i], bottom[j], top[j], top[i])   # 수직 옆면(항상 평면)
    end
    grp
  end

  def run(json_path)
    model = Sketchup.active_model
    walls = load_walls(json_path)
    corners = pair_corners(walls)

    model.start_operation("코너 배치 v3", true)
    old = model.entities.grep(Sketchup::Group).select { |g| g.name == TOP_GROUP }
    model.entities.erase_entities(old) unless old.empty?
    top_grp = model.entities.add_group; top_grp.name = TOP_GROUP

    made = 0
    corners.each do |wa, wb, ct|
      tmpl  = ct == "outcorner" ? OUT_TMPL : IN_TMPL
      reach = REACH[ct] or raise "unknown corner_type #{ct}"

      # 3.1 방향벡터
      ua = v_norm(v_sub(wa["local_coords"][1], wa["local_coords"][0]))
      ub = v_norm(v_sub(wb["local_coords"][1], wb["local_coords"][0]))
      na = wa["outward_normal_xy"]; nb = wb["outward_normal_xy"]   # 그대로 사용
      # 3.2 직각 검증
      raise "직각 아님(코너 #{wa['object_id']})" if (v_dot(na,ub).abs - 1).abs > 1e-3 || (v_dot(nb,ua).abs - 1).abs > 1e-3
      # 3.3 안쪽 꼭짓점
      ta = wa.dig("dimensions_mm","thickness").to_f; tb = wb.dig("dimensions_mm","thickness").to_f
      ov = wa["local_coords"][1]
      inv = [ov[0]-na[0]*ta-nb[0]*tb, ov[1]-na[1]*ta-nb[1]*tb]

      # 3.6 레퍼런스 지붕높이(파이프라인과 동일하게 1자리 반올림)
      alen = wa.dig("dimensions_mm","length"); blen = wb.dig("dimensions_mm","length")
      fa = wa.dig("dimensions_mm","height").to_f; fb = wb.dig("dimensions_mm","height").to_f
      ga = wa["gable_profile"]; gb = wb["gable_profile"]
      a_zs = roofline_z_at(alen-reach, ga, alen, fa).round(1)
      a_ze = roofline_z_at(alen,       ga, alen, fa).round(1)
      b_zs = roofline_z_at(0.0,        gb, blen, fb).round(1)
      b_ze = roofline_z_at(reach,      gb, blen, fb).round(1)
      ref_z = [a_ze, b_zs].max
      slope_a = (ref_z - a_zs) / reach     # leg_a proj = -v
      slope_b = (b_ze - ref_z) / reach     # leg_b proj = +u
      flat_top = [a_zs,a_ze,b_zs,b_ze].max + 250.0

      legs = split_legs(tmpl)
      pid = "c-#{wa['object_id'][-3,3]}-#{wb['object_id'][-3,3]}"
      corner_grp = top_grp.entities.add_group; corner_grp.name = pid

      [:a, :b].each do |ln|
        idxs = legs[ln]
        xy = []; zt = []
        idxs.each do |ti|
          u,v = tmpl[ti]
          if ln == :a
            xy << world_a(u,v,inv,ua,na)
            z = ref_z + slope_a*(-v) + MARGIN_MM
          else
            xy << world_b(u,v,inv,ub,nb)
            z = ref_z + slope_b*(u) + MARGIN_MM
          end
          zt << [0.0, [flat_top, z].min].max.round(6)   # clamp + 6자리(★ Points not planar 방지)
        end
        build_leg(corner_grp.entities, xy, zt, "#{pid}-leg_#{ln}")
      end
      made += 1
    end

    model.commit_operation
    model.active_view.zoom_extents
    puts "─"*56
    puts "코너 #{made}개 배치 완료 (각 코너 leg_a/leg_b 2솔리드) → 그룹 '#{TOP_GROUP}'"
    puts "회전/반전/boolean 미사용 · 정점별 z 트림 · 되돌리기: Edit > Undo '코너 배치 v3'"
    puts "─"*56
    made
  rescue StandardError => e
    model.abort_operation rescue nil
    puts "실패: #{e.message}"
    puts e.backtrace.first(5)
    raise
  end
end
