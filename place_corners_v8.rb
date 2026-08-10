# -*- coding: utf-8 -*-
# place_corners_v8.rb — 코너 배치 (지시서 v5: 벽 방향을 point-in-polygon으로 직접 판정)
# ---------------------------------------------------------------------------
# 지시서 v5 확정 (corner_oracle_v5.json 114정점과 0.0005mm 일치 검증):
#   v4와 배치 공식은 동일. 다른 점은 "na/nb 결정 방법"뿐 —
#   v4는 "CW면 -90°" 가정을 썼다가 8개 벽 전부 뒤집혔음(인코너가 벽에서 464mm 떠 있던 원인).
#   v5는 가정 없이 벽마다 직접 판정:
#     벽 중점에서 저장된 outward_normal 방향으로 5mm 나간 점이 건물 폴리곤 '안'이면
#     → 저장값이 반전된 것 → na = -저장값. 아니면 저장값 그대로.
#     (이 건물에선 wall.auto.002/004 2개만 반전이었음.)
#   나머지: 도형 통짜, 단일 강체변환(mirror=아웃코너, -ua에 맞는 회전 k), 높이 7000 평평.
#
# 실행: load '.../place_corners_v8.rb' ; BOS_Corners8.run('.../standard_objects.json')
# 되돌리기: Edit > Undo "코너 배치 v8"
# ---------------------------------------------------------------------------
require 'json'

module BOS_Corners8
  TOP_GROUP = "BOS_CORNERS_V8"
  Z_HEIGHT_MM = 7000.0
  COORD_EPS = 1.0
  PROBE_MM = 5.0
  OUT_TMPL = [[208,208],[586,208],[586,106],[575,106],[561,118],[548,118],[548,0],
              [0,0],[0,548],[117,548],[117,561],[106,575],[106,586],[208,586]].freeze
  IN_TMPL  = [[0,585],[0,0],[585.96,0],[585.96,102],[574.96,102],[560.96,90],[547.96,90],
              [547.96,208],[208,208],[208,548.29],[91,548],[91,561],[102,575],[102,586],[0,586]].freeze

  module_function

  def v_norm(v); l=Math.hypot(v[0],v[1]); raise "zero-length wall" if l<1e-9; [v[0]/l,v[1]/l]; end
  def ua_of(w); v_norm([w["local_coords"][1][0]-w["local_coords"][0][0],
                        w["local_coords"][1][1]-w["local_coords"][0][1]]); end
  def rk(x,y,k); k.times{ x,y = -y,x }; [x,y]; end

  # ray casting point-in-polygon
  def pip(pt, poly)
    x,y = pt; inside=false; n=poly.size; j=n-1
    n.times do |i|
      xi,yi = poly[i]; xj,yj = poly[j]
      inside = !inside if ((yi>y) != (yj>y)) && (x < (xj-xi)*(y-yi)/(yj-yi).to_f + xi)
      j = i
    end
    inside
  end

  def load_walls(path)
    d=JSON.parse(File.read(path)); objs=d.is_a?(Hash) ? (d["objects"]||d.values.find{|v|v.is_a?(Array)}) : d
    objs.select{|o| o["object_id"].to_s.start_with?("wall.auto")}
  end
  def order_walls(walls)
    used={}; chain=[walls[0]]; used[walls[0].object_id]=true
    while chain.size < walls.size
      e=chain[-1]["local_coords"][1]
      nxt=walls.find{|w| !used[w.object_id] && Math.hypot(w["local_coords"][0][0]-e[0], w["local_coords"][0][1]-e[1])<=COORD_EPS}
      break unless nxt
      chain<<nxt; used[nxt.object_id]=true
    end
    chain
  end

  # v5: 벽마다 point-in-polygon으로 저장 normal 반전 여부 직접 판정
  def corrected_normals(ordered)
    poly = ordered.map{|w| w["local_coords"][0]}   # 건물 폴리곤 = 벽 시작점 순서
    na={}; flipped=[]
    ordered.each do |w|
      s=w["local_coords"][0]; e=w["local_coords"][1]
      mid=[(s[0]+e[0])/2.0, (s[1]+e[1])/2.0]
      sn=w["outward_normal_xy"]
      probe=[mid[0]+PROBE_MM*sn[0], mid[1]+PROBE_MM*sn[1]]
      if pip(probe, poly)          # 저장 방향이 안쪽을 가리킴 → 반전됨
        na[w["object_id"]]=[-sn[0], -sn[1]]; flipped<<w["object_id"]
      else
        na[w["object_id"]]=sn
      end
    end
    [na, flipped]
  end

  def run(json_path)
    model=Sketchup.active_model
    walls=load_walls(json_path)
    ordered=order_walls(walls)
    na_of, flipped = corrected_normals(ordered)

    model.start_operation("코너 배치 v8", true)
    # 이전 결과 제거: 루트의 코너 컴포넌트(c-...) + 옛 래퍼 그룹, 그리고 고아 정의 purge
    #   (purge 안 하면 재실행 시 이름 충돌로 c-001-#9 처럼 붙음)
    old = model.entities.grep(Sketchup::ComponentInstance).select{|c| c.definition.name.to_s =~ /\Ac[-_]\d/i}
    old += model.entities.grep(Sketchup::Group).select{|g| g.name==TOP_GROUP}
    model.entities.erase_entities(old) unless old.empty?
    model.definitions.purge_unused

    made=0; n=ordered.size
    n.times do |i|
      wa=ordered[i]; wb=ordered[(i+1)%n]
      ct=wa["corner_ends"]["right"]
      raise "타입불일치 #{wa['object_id']}" unless ct==wb["corner_ends"]["left"]
      tmpl = ct=="outcorner" ? OUT_TMPL : IN_TMPL

      ua=ua_of(wa)
      na=na_of[wa["object_id"]]; nb=na_of[wb["object_id"]]
      ta=wa.dig("dimensions_mm","thickness").to_f; tb=wb.dig("dimensions_mm","thickness").to_f
      ov=wa["local_coords"][1]
      inv=[ov[0]-na[0]*ta-nb[0]*tb, ov[1]-na[1]*ta-nb[1]*tb]

      mirror = (ct=="outcorner")
      tgt=[-ua[0],-ua[1]]
      k=(0..3).find{|kk| a=rk(0,1,kk); (a[0]-tgt[0]).abs<1e-6 && (a[1]-tgt[1]).abs<1e-6}
      raise "회전 k 없음 #{wa['object_id']}" if k.nil?

      # 기준점: 도형의 "내부 오목한 점"을 벽 안쪽_점(inv)에 맞춘다.
      #   아웃코너 오목점 = 팔꿈치 (208,208) → 오목팔꿈치가 inv에 닿고 돌출은 벽 바깥으로.
      #   인코너는 기존 (0,0) 유지(건드리지 않음).
      ref = (ct=="outcorner") ? [208,208] : [0,0]
      rrx, rry = rk((mirror ? -ref[0] : ref[0]), ref[1], k)
      pts = tmpl.map{|u,v|
        up = mirror ? -u : u
        x,y = rk(up, v, k)
        Geom::Point3d.new((inv[0]+x-rrx).mm, (inv[1]+y-rry).mm, 0)
      }
      pid="c-#{wa['object_id'][-3,3]}-#{wb['object_id'][-3,3]}"
      corner=model.entities.add_group      # ★ 래퍼 없이 루트에 직접 → 각 코너가 독립 컴포넌트(정의)
      f=corner.entities.add_face(pts)
      raise "면 실패 #{pid}" unless f
      f.reverse! if f.normal.z<0
      f.pushpull(Z_HEIGHT_MM.mm)
      corner.name=pid
      ci=corner.to_component; ci.definition.name=pid   # 코너 1개 = 컴포넌트 정의 1개
      made+=1
    end

    model.commit_operation; model.active_view.zoom_extents
    puts "─"*56
    puts "코너 #{made}개 = 루트 컴포넌트 #{made}개 (c-###-###, 각각 독립 정의)"
    puts "저장 normal 반전 감지(교정)된 벽: #{flipped.empty? ? '없음' : flipped.join(', ')}"
    puts "다리분할·감김가정 없음 · na는 point-in-polygon 직접판정 · 높이 #{Z_HEIGHT_MM.to_i}mm · Undo '코너 배치 v8'"
    puts "─"*56
    made
  rescue StandardError => e
    model.abort_operation rescue nil
    puts "실패: #{e.message}"; puts e.backtrace.first(6); raise
  end
end
