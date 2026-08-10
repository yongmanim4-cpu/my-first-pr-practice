# -*- coding: utf-8 -*-
# place_corners_v6.rb — 코너 배치 (지시서 v3: 통짜 DXF 강체 이동+회전+반전)
# ---------------------------------------------------------------------------
# v3 원칙:
#   - 도형(LIB_OUTCORNER/LIB_INCORNER)은 DXF 절대값 그대로. 나누지 않고 재계산 없이, 이동·회전만.
#   - 코너 1개 = 컴포넌트 1개 (통짜 L 하나). 다리로 안 쪼갬 → 벌어짐 없음.
#   - 회전/반전은 벽 벡터에서 직접: 변환의 로컬 x축=ub, y축=-ua, 원점=안쪽꼭짓점.
#     (축 기저를 직접 넣으므로 회전각·반전 판단이 없음 — 부호에 정답이 들어있음)
#   - 지붕 트림 없음, 높이 7000mm 평평.
#
# 실행: load '.../place_corners_v6.rb' ; BOS_Corners6.run('.../standard_objects.json')
# 되돌리기: Edit > Undo "코너 배치 v6"
# ---------------------------------------------------------------------------
require 'json'

module BOS_Corners6
  TOP_GROUP = "BOS_CORNERS_V6"
  Z_HEIGHT_MM = 7000.0
  COORD_EPS = 1.0
  OUT_TMPL = [[208,208],[586,208],[586,106],[575,106],[561,118],[548,118],[548,0],
              [0,0],[0,548],[117,548],[117,561],[106,575],[106,586],[208,586]].freeze
  IN_TMPL  = [[0,585],[0,0],[585.96,0],[585.96,102],[574.96,102],[560.96,90],[547.96,90],
              [547.96,208],[208,208],[208,548.29],[91,548],[91,561],[102,575],[102,586],[0,586]].freeze

  module_function

  def v_sub(a,b); [a[0]-b[0],a[1]-b[1]]; end
  def v_dot(a,b); a[0]*b[0]+a[1]*b[1]; end
  def v_norm(v); l=Math.hypot(v[0],v[1]); raise "zero-length wall" if l<1e-9; [v[0]/l,v[1]/l]; end

  # DXF 좌표로 LIB 컴포넌트(통짜 L, 7000mm) 정의 생성(없을 때만). 원점=(0,0)=기준점.
  def ensure_lib(model)
    { "LIB_OUTCORNER" => OUT_TMPL, "LIB_INCORNER" => IN_TMPL }.each do |name, tmpl|
      next if model.definitions[name]
      g = model.entities.add_group
      f = g.entities.add_face(tmpl.map { |x,y| Geom::Point3d.new(x.mm, y.mm, 0) })
      raise "LIB 면 실패 #{name}" unless f
      f.reverse! if f.normal.z < 0
      f.pushpull(Z_HEIGHT_MM.mm)
      inst = g.to_component; inst.definition.name = name; inst.erase!
    end
  end

  def load_walls(path)
    d=JSON.parse(File.read(path)); objs=d.is_a?(Hash) ? (d["objects"]||d.values.find{|v|v.is_a?(Array)}) : d
    objs.select{|o| o["object_id"].to_s.start_with?("wall.auto")}
  end
  def pair_corners(walls)
    walls.map{|wa|
      e=wa["local_coords"][1]
      wb=walls.find{|w| !w.equal?(wa) && Math.hypot(w["local_coords"][0][0]-e[0], w["local_coords"][0][1]-e[1])<=COORD_EPS}
      next nil unless wb
      ct=wa["corner_ends"]["right"]; raise "타입불일치 #{wa['object_id']}" unless ct==wb["corner_ends"]["left"]
      [wa,wb,ct]
    }.compact
  end

  def run(json_path)
    model=Sketchup.active_model
    corners=pair_corners(load_walls(json_path))
    model.start_operation("코너 배치 v6", true)
    ensure_lib(model)
    old=model.entities.grep(Sketchup::Group).select{|g| g.name==TOP_GROUP}
    model.entities.erase_entities(old) unless old.empty?
    top=model.entities.add_group; top.name=TOP_GROUP

    made=0
    corners.each do |wa,wb,ct|
      defn = model.definitions[ct=="outcorner" ? "LIB_OUTCORNER" : "LIB_INCORNER"]
      ua=v_norm(v_sub(wa["local_coords"][1],wa["local_coords"][0]))
      ub=v_norm(v_sub(wb["local_coords"][1],wb["local_coords"][0]))
      na=wa["outward_normal_xy"]; nb=wb["outward_normal_xy"]
      raise "직각아님 #{wa['object_id']}" if (v_dot(na,ub).abs-1).abs>1e-3 || (v_dot(nb,ua).abs-1).abs>1e-3
      ta=wa.dig("dimensions_mm","thickness").to_f; tb=wb.dig("dimensions_mm","thickness").to_f
      ov=wa["local_coords"][1]
      inv=[ov[0]-na[0]*ta-nb[0]*tb, ov[1]-na[1]*ta-nb[1]*tb]

      # 강체 변환: 로컬 x축=ub, y축=-ua, 원점=안쪽꼭짓점. (회전각·반전 판정 없음)
      xaxis = Geom::Vector3d.new(ub[0], ub[1], 0)
      yaxis = Geom::Vector3d.new(-ua[0], -ua[1], 0)
      zaxis = Geom::Vector3d.new(0, 0, 1)
      origin = Geom::Point3d.new(inv[0].mm, inv[1].mm, 0)
      t = Geom::Transformation.new(xaxis, yaxis, zaxis, origin)

      pid="c-#{wa['object_id'][-3,3]}-#{wb['object_id'][-3,3]}"
      corner=top.entities.add_group
      inst=corner.entities.add_instance(defn, t)   # 통짜 인스턴스 1개
      inst.name=pid
      corner.name=pid; corner.to_component.definition.name=pid
      made+=1
    end

    model.commit_operation; model.active_view.zoom_extents
    puts "─"*56
    puts "코너 #{made}개 = 컴포넌트 #{made}개 (통짜 L 강체배치, 벌어짐 없음) → '#{TOP_GROUP}'"
    puts "이동+축기저 회전/반전만 · 다리분할·boolean 없음 · 높이 #{Z_HEIGHT_MM.to_i}mm · Undo '코너 배치 v6'"
    puts "─"*56
    made
  rescue StandardError => e
    model.abort_operation rescue nil
    puts "실패: #{e.message}"; puts e.backtrace.first(6); raise
  end
end
