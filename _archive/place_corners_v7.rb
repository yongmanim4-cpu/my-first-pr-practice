# -*- coding: utf-8 -*-
# place_corners_v7.rb — 코너 배치 (지시서 v4: 통짜 도형, 단일 강체변환, 오라클 검증)
# ---------------------------------------------------------------------------
# v4 확정 알고리즘 (corner_oracle_v4.json 114정점과 0.0048mm 일치 검증):
#   - 도형(14/15점)을 나누지 않고, 점마다 다른 공식 없이, 전체에 한 번의 변환.
#   - na/nb는 stored outward_normal_xy 를 믿지 않고 건물 폐곡선 감김에서 재계산(002/004 버그 교정).
#   - 변환: mirror=(아웃코너), (0,1)을 반시계 90*k 돌린 값이 -ua 가 되는 k 로 회전.
#     각 점 (u,v): u'=(mirror?-u:u); (x,y)=rot_ccw90^k(u',v); world = inner_vertex + (x,y).
#   - 지붕 트림 없음, 높이 7000mm 평평. 코너 1개 = 컴포넌트 1개(통짜, 안 벌어짐).
#
# 실행: load '.../place_corners_v7.rb' ; BOS_Corners7.run('.../standard_objects.json')
# 되돌리기: Edit > Undo "코너 배치 v7"
# ---------------------------------------------------------------------------
require 'json'

module BOS_Corners7
  TOP_GROUP = "BOS_CORNERS_V7"
  Z_HEIGHT_MM = 7000.0
  COORD_EPS = 1.0
  OUT_TMPL = [[208,208],[586,208],[586,106],[575,106],[561,118],[548,118],[548,0],
              [0,0],[0,548],[117,548],[117,561],[106,575],[106,586],[208,586]].freeze
  IN_TMPL  = [[0,585],[0,0],[585.96,0],[585.96,102],[574.96,102],[560.96,90],[547.96,90],
              [547.96,208],[208,208],[208,548.29],[91,548],[91,561],[102,575],[102,586],[0,586]].freeze

  module_function

  def v_norm(v); l=Math.hypot(v[0],v[1]); raise "zero-length wall" if l<1e-9; [v[0]/l,v[1]/l]; end
  def ua_of(w); v_norm([w["local_coords"][1][0]-w["local_coords"][0][0],
                        w["local_coords"][1][1]-w["local_coords"][0][1]]); end
  def rot_p90(x,y); [-y,x]; end   # +90 반시계
  def rot_m90(x,y); [y,-x]; end   # -90 시계
  def rk(x,y,k); k.times{ x,y = -y,x }; [x,y]; end   # 반시계 90*k

  def load_walls(path)
    d=JSON.parse(File.read(path)); objs=d.is_a?(Hash) ? (d["objects"]||d.values.find{|v|v.is_a?(Array)}) : d
    objs.select{|o| o["object_id"].to_s.start_with?("wall.auto")}
  end

  # 벽들을 폐곡선 순서로 정렬(다음 벽 시작 ≈ 현재 벽 끝)
  def order_walls(walls)
    used={}; chain=[walls[0]]; used[walls[0].object_id]=true
    while chain.size < walls.size
      e=chain[-1]["local_coords"][1]
      nxt=walls.find{|w| !used[w.object_id] &&
        Math.hypot(w["local_coords"][0][0]-e[0], w["local_coords"][0][1]-e[1])<=COORD_EPS}
      break unless nxt
      chain<<nxt; used[nxt.object_id]=true
    end
    chain
  end

  # 2.2 감김 방향에서 각 벽 외측법선 재계산
  def normals_by_winding(ordered)
    poly=ordered.map{|w| w["local_coords"][1]}
    area=0.0; n=poly.size; n.times{|i| a=poly[i]; b=poly[(i+1)%n]; area+=a[0]*b[1]-b[0]*a[1] }
    cw = area < 0
    na={}
    ordered.each{|w| u=ua_of(w); na[w["object_id"]] = cw ? rot_m90(u[0],u[1]) : rot_p90(u[0],u[1]) }
    [na, cw]
  end

  def run(json_path)
    model=Sketchup.active_model
    walls=load_walls(json_path)
    ordered=order_walls(walls)
    na_of, cw = normals_by_winding(ordered)

    model.start_operation("코너 배치 v7", true)
    old=model.entities.grep(Sketchup::Group).select{|g| g.name==TOP_GROUP}
    model.entities.erase_entities(old) unless old.empty?
    top=model.entities.add_group; top.name=TOP_GROUP

    made=0; n=ordered.size
    n.times do |i|
      wa=ordered[i]; wb=ordered[(i+1)%n]
      ct=wa["corner_ends"]["right"]
      raise "타입불일치 #{wa['object_id']}" unless ct==wb["corner_ends"]["left"]
      tmpl = ct=="outcorner" ? OUT_TMPL : IN_TMPL

      ua=ua_of(wa)
      na=na_of[wa["object_id"]]; nb=na_of[wb["object_id"]]   # 재계산값(재계산 금지 아님 — v4는 재계산)
      ta=wa.dig("dimensions_mm","thickness").to_f; tb=wb.dig("dimensions_mm","thickness").to_f
      ov=wa["local_coords"][1]
      inv=[ov[0]-na[0]*ta-nb[0]*tb, ov[1]-na[1]*ta-nb[1]*tb]

      mirror = (ct=="outcorner")
      tgt=[-ua[0],-ua[1]]
      k=(0..3).find{|kk| a=rk(0,1,kk); (a[0]-tgt[0]).abs<1e-6 && (a[1]-tgt[1]).abs<1e-6}
      raise "회전 k 없음 #{wa['object_id']}" if k.nil?

      pts = tmpl.map{|u,v|
        up = mirror ? -u : u
        x,y = rk(up, v, k)
        Geom::Point3d.new((inv[0]+x).mm, (inv[1]+y).mm, 0)
      }
      pid="c-#{wa['object_id'][-3,3]}-#{wb['object_id'][-3,3]}"
      corner=top.entities.add_group
      f=corner.entities.add_face(pts)
      raise "면 실패 #{pid}" unless f
      f.reverse! if f.normal.z<0
      f.pushpull(Z_HEIGHT_MM.mm)
      corner.name=pid; corner.to_component.definition.name=pid
      made+=1
    end

    model.commit_operation; model.active_view.zoom_extents
    puts "─"*56
    puts "코너 #{made}개 = 컴포넌트 #{made}개 (통짜 단일변환, 감김=#{cw ? 'CW':'CCW'}) → '#{TOP_GROUP}'"
    puts "다리분할·재계산·boolean 없음 · na/nb 감김재계산 · 높이 #{Z_HEIGHT_MM.to_i}mm · Undo '코너 배치 v7'"
    puts "─"*56
    made
  rescue StandardError => e
    model.abort_operation rescue nil
    puts "실패: #{e.message}"; puts e.backtrace.first(6); raise
  end
end
