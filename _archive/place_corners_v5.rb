# -*- coding: utf-8 -*-
# place_corners_v5.rb — 코너 배치 (지시서 v2 + "코너 1개 = 솔리드 1개")
# ---------------------------------------------------------------------------
# 요구: 코너 하나 = 다리 a/b가 아니라 아예 하나의 객체(솔리드) 하나.
#   - 두 다리를 이어 단순 다각형이 되면 → 결합 외곽선 한 면 pushpull (한 솔리드)
#   - 한쪽 다리가 반전되어 겹치면 → 두 다리 pushpull 후 union(합집합) → 한 솔리드
#   회전·반전 판정 없음(2.4 선형결합, 오라클 xy 0.0mm 검증). 지붕 트림 없음, 높이 7000 평평.
#
# 실행: load '.../place_corners_v5.rb' ; BOS_Corners5.run('.../standard_objects.json')
# 되돌리기: Edit > Undo "코너 배치 v5"
# ---------------------------------------------------------------------------
require 'json'

module BOS_Corners5
  TOP_GROUP = "BOS_CORNERS_V5"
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

  def split_legs(tmpl)
    n=tmpl.length; oi=tmpl.index{|u,v|u==0&&v==0}; hi=tmpl.index{|u,v|u==v&&u>0}
    arc=lambda{|s,e| r=[]; i=s; loop{ r<<i; break if i==e; i=(i+1)%n }; r}
    a1=arc.call(oi,hi); a2=arc.call(hi,oi)
    legs={}
    [a1,a2].each{|idxs| p=tmpl[idxs[1]]; legs[p[1]>=p[0] ? :a : :b]=idxs}
    # origin→hub 호가 leg_a면 [a1=leg_a, a2=leg_b], 아니면 반대. 결합순서 위해 반환.
    { legs: legs, origin_to_hub: a1, hub_to_origin: a2 }
  end

  def world_a(u,v,i,ua,na); [i[0]+(-v)*ua[0]+u*na[0], i[1]+(-v)*ua[1]+u*na[1]]; end
  def world_b(u,v,i,ub,nb); [i[0]+u*ub[0]+v*nb[0], i[1]+u*ub[1]+v*nb[1]]; end

  # 자기교차 검사(단순 다각형?)
  def seg_x(a,b,c,d)
    d1=(b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0]); d2=(b[0]-a[0])*(d[1]-a[1])-(b[1]-a[1])*(d[0]-a[0])
    d3=(d[0]-c[0])*(a[1]-c[1])-(d[1]-c[1])*(a[0]-c[0]); d4=(d[0]-c[0])*(b[1]-c[1])-(d[1]-c[1])*(b[0]-c[0])
    ((d1>0&&d2<0)||(d1<0&&d2>0)) && ((d3>0&&d4<0)||(d3<0&&d4>0))
  end
  def simple?(p)
    n=p.length
    n.times{|i| n.times{|j| next if j<=i; next if (i+1)%n==j || (j+1)%n==i || i==j
      return false if seg_x(p[i],p[(i+1)%n],p[j],p[(j+1)%n]) }}
    true
  end

  def to_pts(xy); xy.map{|x,y| Geom::Point3d.new(x.mm, y.mm, 0)}; end
  def push_face(ents, xy)
    f=ents.add_face(to_pts(xy)); raise "면 생성 실패" unless f
    f.reverse! if f.normal.z<0; f.pushpull(Z_HEIGHT_MM.mm); f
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
    model.start_operation("코너 배치 v5", true)
    old=model.entities.grep(Sketchup::Group).select{|g| g.name==TOP_GROUP}
    model.entities.erase_entities(old) unless old.empty?
    top=model.entities.add_group; top.name=TOP_GROUP

    made=0; unioned=0; singled=0
    corners.each do |wa,wb,ct|
      tmpl = ct=="outcorner" ? OUT_TMPL : IN_TMPL
      ua=v_norm(v_sub(wa["local_coords"][1],wa["local_coords"][0]))
      ub=v_norm(v_sub(wb["local_coords"][1],wb["local_coords"][0]))
      na=wa["outward_normal_xy"]; nb=wb["outward_normal_xy"]
      raise "직각아님 #{wa['object_id']}" if (v_dot(na,ub).abs-1).abs>1e-3 || (v_dot(nb,ua).abs-1).abs>1e-3
      ta=wa.dig("dimensions_mm","thickness").to_f; tb=wb.dig("dimensions_mm","thickness").to_f
      ov=wa["local_coords"][1]; inv=[ov[0]-na[0]*ta-nb[0]*tb, ov[1]-na[1]*ta-nb[1]*tb]

      sp=split_legs(tmpl); legs=sp[:legs]
      xy_a = legs[:a].map{|t| u,v=tmpl[t]; world_a(u,v,inv,ua,na)}
      xy_b = legs[:b].map{|t| u,v=tmpl[t]; world_b(u,v,inv,ub,nb)}
      # 결합 외곽선: (hub→origin 호를 world_b) + (origin→hub 호를 world_a, origin 제외)
      seq_b = sp[:hub_to_origin].map{|t| u,v=tmpl[t]; world_b(u,v,inv,ub,nb)}
      seq_a = sp[:origin_to_hub].map{|t| u,v=tmpl[t]; world_a(u,v,inv,ua,na)}
      combined = seq_b + seq_a[1..-1]

      pid="c-#{wa['object_id'][-3,3]}-#{wb['object_id'][-3,3]}"
      corner=top.entities.add_group

      if simple?(combined)
        push_face(corner.entities, combined)            # 한 면 → 한 솔리드
        singled+=1
      else
        ga=corner.entities.add_group; push_face(ga.entities, xy_a)
        gb=corner.entities.add_group; push_face(gb.entities, xy_b)
        u = (ga.manifold? && gb.manifold?) ? ga.union(gb) : nil
        unioned+=1 if u
      end
      corner.name=pid; corner.to_component.definition.name=pid
      made+=1
    end

    model.commit_operation; model.active_view.zoom_extents
    puts "─"*56
    puts "코너 #{made}개 = 컴포넌트 #{made}개 (단일면 #{singled} / union #{unioned}) → '#{TOP_GROUP}'"
    puts "회전·반전판정·boolean트림 없음 · 높이 #{Z_HEIGHT_MM.to_i}mm · Undo '코너 배치 v5'"
    puts "─"*56
    made
  rescue StandardError => e
    model.abort_operation rescue nil
    puts "실패: #{e.message}"; puts e.backtrace.first(6); raise
  end
end
