# -*- coding: utf-8 -*-
# extract_walls.rb — 벽 추출 v2 (지시서 v2: 개구부 자동 인식 추가)
# ---------------------------------------------------------------------------
# 순서: 코너 배치(v8) → 코너 트림(trim_corners_to_roof) → [이 스크립트].
#   1) 각 벽 = 164mm 두께 박스(local_coords 전체 구간, 안쪽 -na 방향, 높이 7000).
#   2) 코너로 벽 트림(직전 요청: 코너.trim(벽), 코너 유지 — 겹침 제거).
#   3) 개구부 자동 인식·절삭: RAW_OPENINGS를 좌표 대조로 벽에 배정(§3.2), 축 자동판별 절삭(§3.3).
#      · 바깥/안쪽 면 2개 기록이 같은 벽이면 하나로 병합. test_01=wall.007 창 1개.
#   4) 지붕 절단 도구(trim과 동일 공식)로 각 벽 트림 후 도구 삭제.
#   na는 point-in-polygon 직접판정(002/004 교정). 좌표 하드코딩 없음(RAW_OPENINGS만 교체).
#
# 실행: load '.../extract_walls.rb' ; ExtractWalls.run('.../standard_objects.json')
# 되돌리기: Edit > Undo "벽 추출 v2".
# ---------------------------------------------------------------------------
require 'json'

module ExtractWalls
  RIDGE_X=-1078.448; RIDGE_Z=4100.415; PITCH_DEG=35.0
  XMIN=-3128.448; XMAX=971.552; YMIN=-114.066; YMAX=6985.934; TOP_Z=20000.0
  WALL_HEIGHT_MM=7000.0; EAVE_HEIGHT_MM=5000.0; PROBE_MM=5.0; COORD_EPS=1.0
  OPENING_OUT_MM=20.0; OPENING_THRU_EXTRA_MM=40.0   # §3.3: 바깥 20mm 시작, 두께+40 관통

  # §3.1 RAW_OPENINGS — 프로젝트마다 standard_objects.json에서 옮겨오는 데이터.
  #   (현재 json엔 위치필드 미포함 → 지시서 §3.1 명시값 사용. json에 x_min_mm 있으면 그걸 우선.)
  RAW_OPENINGS = [
    {"wall_normal"=>[1,0],  "x_min"=>921.55, "x_max"=>921.55, "y_min"=>3078.6, "y_max"=>4191.6, "sill"=>583.25, "height"=>1466.0},
    {"wall_normal"=>[-1,0], "x_min"=>757.55, "x_max"=>757.55, "y_min"=>3078.6, "y_max"=>4191.6, "sill"=>583.25, "height"=>1466.0},
  ].freeze

  # §3 정밀 조이너리 단면 (BOS_W_R.joinery.dxf 실측, u=벽두께방향[내측0/외측-164], v=높이z).
  #   원점(0,0)=정점2=생성기준점(내측면 변곡점). 닫힌 폴리곤 15정점, 35° 물매 전용.
  JOINERY_PROFILE_UV = [
    [-18.045,158.273],[62.256,43.592],[0.0,0.0],[0.0,-38.0],[-74.0,-38.0],[-74.0,-50.0],
    [-62.0,-64.0],[-62.0,-76.0],[-152.0,-76.0],[-164.0,-76.0],[-164.0,186.697],[-110.546,224.126],
    [-42.29,126.647],[-32.46,133.53],[-27.875,151.39]
  ].freeze
  JOINERY_DXF_THICKNESS_MM = 164.0   # 이 도면의 벽두께 기준(다르면 에러)

  module_function

  def tanp; Math.tan(PITCH_DEG*Math::PI/180.0); end
  def z_roof(x); RIDGE_Z-(x-RIDGE_X).abs*tanp; end
  def build_roof_tool(ents)
    xz=[[XMIN,z_roof(XMIN)],[RIDGE_X,RIDGE_Z],[XMAX,z_roof(XMAX)],[XMAX,TOP_Z],[XMIN,TOP_Z]]
    g=ents.add_group; f=g.entities.add_face(xz.map{|x,z| Geom::Point3d.new(x.mm,YMIN.mm,z.mm)})
    raise "지붕도구 면 실패" unless f
    f.reverse! if f.normal.y<0; f.pushpull((YMAX-YMIN).mm)
    i=g.to_component; i.definition.name="ROOF_CUT_TOOL_FOR_WALLS"; i
  end
  def pip(pt,poly)
    x,y=pt;inside=false;n=poly.size;j=n-1
    n.times{|i| xi,yi=poly[i];xj,yj=poly[j]; inside=!inside if ((yi>y)!=(yj>y))&&(x<(xj-xi)*(y-yi)/(yj-yi).to_f+xi); j=i}; inside
  end
  def load_walls(path)
    d=JSON.parse(File.read(path)); objs=d.is_a?(Hash) ? (d["objects"]||d.values.find{|v|v.is_a?(Array)}):d
    [objs.select{|o|o["object_id"].to_s.start_with?("wall.auto")}, d]
  end
  def order_walls(walls)
    used={};chain=[walls[0]];used[walls[0].object_id]=true
    while chain.size<walls.size
      e=chain[-1]["local_coords"][1]
      nxt=walls.find{|w| !used[w.object_id]&&Math.hypot(w["local_coords"][0][0]-e[0],w["local_coords"][0][1]-e[1])<=COORD_EPS}
      break unless nxt; chain<<nxt; used[nxt.object_id]=true
    end; chain
  end
  def corrected_na(ordered)
    poly=ordered.map{|w|w["local_coords"][0]};na={};flip=[]
    ordered.each{|w| s=w["local_coords"][0];e=w["local_coords"][1];mid=[(s[0]+e[0])/2.0,(s[1]+e[1])/2.0]
      sn=w["outward_normal_xy"];pr=[mid[0]+PROBE_MM*sn[0],mid[1]+PROBE_MM*sn[1]]
      if pip(pr,poly) then na[w["object_id"]]=[-sn[0],-sn[1]];flip<<w["object_id"] else na[w["object_id"]]=sn end}
    [na,flip]
  end

  # json에 위치필드 있으면 그걸, 없으면 RAW_OPENINGS
  def raw_openings(data)
    ops=(data["derived_info"]||{})["openings"]||[]
    if ops.any?{|o| o.key?("x_min_mm")}
      ops.map{|o| {"wall_normal"=>o["wall_normal"][0,2],"x_min"=>o["x_min_mm"],"x_max"=>o["x_max_mm"],
                   "y_min"=>o["y_min_mm"],"y_max"=>o["y_max_mm"],"sill"=>o["sill_height_mm"],"height"=>o["height_mm"]}}
    else
      RAW_OPENINGS.map(&:dup)
    end
  end

  # §3.2 개구부→벽 매칭 (좌표 대조, 병합)
  def match_openings(raw, walls)
    res=[]
    raw.each do |op|
      if (op["x_min"]-op["x_max"]).abs<COORD_EPS then axis=:vert; fixed=op["x_min"]; vmin=op["y_min"]; vmax=op["y_max"]
      elsif (op["y_min"]-op["y_max"]).abs<COORD_EPS then axis=:horz; fixed=op["y_min"]; vmin=op["x_min"]; vmax=op["x_max"]
      else next end   # 축 비정렬 → 건너뜀
      walls.each do |w|
        s=w["local_coords"][0];e=w["local_coords"][1];na=w["outward_normal_xy"];t=w.dig("dimensions_mm","thickness").to_f
        wvert=(s[0]-e[0]).abs<COORD_EPS
        next unless (axis==:vert)==wvert
        if axis==:vert then outer=s[0]; inner=s[0]-na[0]*t; span=[s[1],e[1]].minmax
        else outer=s[1]; inner=s[1]-na[1]*t; span=[s[0],e[0]].minmax end
        next unless (fixed-outer).abs<COORD_EPS || (fixed-inner).abs<COORD_EPS   # 면 일치
        next unless vmin>=span[0]-COORD_EPS && vmax<=span[1]+COORD_EPS           # 구간 포함
        res << {wall_id:w["object_id"], wall:w, axis:axis, vmin:vmin, vmax:vmax, sill:op["sill"], height:op["height"]}
        break
      end
    end
    res.uniq{|r| [r[:wall_id], r[:vmin].round(1), r[:vmax].round(1), r[:sill], r[:height]]}   # §3.5 병합
  end

  # §3.3 개구부 절삭 (축 자동판별, 완전 관통 subtract). 반환=구멍 뚫린 새 벽.
  def cut_opening(model, wall_ci, wdata, na, m)
    t=wdata.dig("dimensions_mm","thickness").to_f
    z0=m[:sill].to_f; z1=z0+m[:height].to_f
    thru=t+OPENING_THRU_EXTRA_MM
    if m[:axis]==:vert
      outer=wdata["local_coords"][0][0]; startc=outer+OPENING_OUT_MM*na[0]
      quad=[[startc,m[:vmin],z0],[startc,m[:vmax],z0],[startc,m[:vmax],z1],[startc,m[:vmin],z1]]
    else
      outer=wdata["local_coords"][0][1]; startc=outer+OPENING_OUT_MM*na[1]
      quad=[[m[:vmin],startc,z0],[m[:vmax],startc,z0],[m[:vmax],startc,z1],[m[:vmin],startc,z1]]
    end
    g=model.entities.add_group
    f=g.entities.add_face(quad.map{|x,y,z| Geom::Point3d.new(x.mm,y.mm,z.mm)})
    return [wall_ci, false, "면생성실패"] unless f
    proj = -(f.normal.x*na[0] + f.normal.y*na[1])    # -na(안쪽) 방향으로 밀기
    f.pushpull((thru*proj).mm)
    hole=g.to_component
    unless wall_ci.respond_to?(:manifold?) && wall_ci.manifold? && hole.manifold?
      hole.erase! rescue nil
      return [wall_ci, false, "non-manifold(벽 #{wall_ci.manifold? rescue '?'}/구멍 #{hole.manifold? rescue '?'})"]
    end
    res = hole.subtract(wall_ci)    # 벽 − 구멍 (self를 target에서 빼기 = wall - hole)
    res ? [res, true, nil] : [wall_ci, false, "subtract 반환 nil"]
  end

  # 처마벽 상단을 "조이너리 바닥선(계단면 v3~v9) 위 전체"로 캡(trim)해 짧게 만든다.
  #   지붕트림이 코너 위 잔재를 없애던 역할을 대신 — 코너트림 '전'에 짧게 만들어야
  #   코너가 벽 끝을 완전히 감싸 잔재가 안 생긴다. 옆면은 벽면 밖 ±50(coplanar 슬리버 방지).
  #   벽 외측 top = z_inf-76(조이너리 외측 바닥)까지 올라와 조이너리와 맞닿음.
  def cap_wall_to_joinery(model, ci, wall_x, nx, z_inf, y0, y1)
    return ci unless ci && (ci.valid? rescue false)
    vh = 20000.0 - z_inf; m = 50.0
    s3,s4,s5,s6,s7,s8,s9 = *JOINERY_PROFILE_UV[3..9]
    cap_uv = [[m, vh], [m, -38.0], s3, s4, s5, s6, s7, s8, s9, [-164.0-m, -76.0], [-164.0-m, vh]]
    cpts = cap_uv.map{|u,v| Geom::Point3d.new((wall_x - nx*(u+164.0)).mm, y0.mm, (z_inf+v).mm)}
    cg = model.entities.add_group
    cf = cg.entities.add_face(cpts)
    return ci unless cf
    cf.reverse! if cf.normal.y < 0
    cf.pushpull((y1-y0).mm)
    cap = cg.to_component; cap.definition.name = "_JCAP_TMP"
    res = (cap.trim(ci) rescue nil)      # ci − cap, cap 유지 → 삭제
    cap.erase! if (cap.valid? rescue false)
    (res && (res.valid? rescue false)) ? res : ci
  end

  def run(json_path)
    model=Sketchup.active_model
    walls, data = load_walls(json_path)
    ordered=order_walls(walls)
    na_of, flipped = corrected_na(ordered)
    # 처마벽(세로벽) = 지붕선 컷 안 함, 높이 5000 연장 / 박공벽(가로벽) = 지붕선 트림
    eave_ids = ordered.select{|w| (w["local_coords"][0][0]-w["local_coords"][1][0]).abs < COORD_EPS}
                      .map{|w| w["object_id"]}

    model.start_operation("벽 추출 v2", true)
    old=model.entities.grep(Sketchup::ComponentInstance).select{|c| c.definition.name.to_s=~/\AWALL_/i}
    model.entities.erase_entities(old) unless old.empty?
    model.definitions.purge_unused

    # 1) 벽 박스
    wall_ci={}   # id → ComponentInstance
    ordered.each do |w|
      s=w["local_coords"][0];e=w["local_coords"][1];na=na_of[w["object_id"]];inw=[-na[0],-na[1]]
      t=w.dig("dimensions_mm","thickness").to_f
      quad=[s,e,[e[0]+inw[0]*t,e[1]+inw[1]*t],[s[0]+inw[0]*t,s[1]+inw[1]*t]]
      g=model.entities.add_group
      f=g.entities.add_face(quad.map{|x,y| Geom::Point3d.new(x.mm,y.mm,0)})
      raise "벽 면 실패 #{w['object_id']}" unless f
      f.reverse! if f.normal.z<0; f.pushpull(EAVE_HEIGHT_MM.mm)   # 모든 벽 5000 (코너 7000이 감쌈)
      nm="WALL_#{w['object_id'][-3,3]}"; g.name=nm; ci=g.to_component; ci.definition.name=nm
      wall_ci[w["object_id"]]=ci
    end

    # 2) 개구부 자동 인식·절삭 — 코너 트림 전, 깨끗한 박스에서(subtract 신뢰성)
    matches=match_openings(raw_openings(data), ordered)
    op_ok=0; op_fail=[]
    matches.each do |m|
      ci=wall_ci[m[:wall_id]]; next unless ci
      res, ok, msg = cut_opening(model, ci, m[:wall], na_of[m[:wall_id]], m)
      wall_ci[m[:wall_id]]=res
      ok ? (op_ok+=1) : (op_fail << "#{m[:wall_id]}:#{msg}")
    end

    # 3) 코너로 벽 트림 (코너 유지)
    corners=model.entities.grep(Sketchup::ComponentInstance).select{|c| n=c.definition.name.to_s; n=~/\Ac[-_]\d/i||n=~/CORNER/i}
    ctrim=0
    wall_ci.each{|id,ci| cur=ci; corners.each{|cc| (begin r=cc.trim(cur); (cur=r;ctrim+=1) if r rescue nil end)}; wall_ci[id]=cur}

    # 4) 지붕 트림 — 박공벽(가로벽)만. 처마벽(세로벽)은 지붕선 컷 안 함(5000 박스 유지).
    tool=build_roof_tool(model.entities)
    wall_ci.keys.each{|id|
      next if eave_ids.include?(id)                # 처마벽 = 지붕선에서 안 자름
      ci=wall_ci[id]; r=(tool.trim(ci) rescue nil); wall_ci[id]=r if r}
    tool.erase!

    # ★ 최종 이름 재설정: subtract/trim이 이름을 잃으므로 WALL_###로 다시 붙임(apply/split이 이 이름으로 찾음)
    model.definitions.purge_unused
    wall_ci.each do |id, ci|
      next unless ci && (ci.valid? rescue false)
      nm="WALL_#{id[-3,3]}"
      ci.name = nm rescue nil
      if ci.is_a?(Sketchup::Group) then (ci.to_component.definition.name = nm rescue nil)
      elsif ci.is_a?(Sketchup::ComponentInstance) then (ci.definition.name = nm rescue nil) end
    end

    model.commit_operation; model.active_view.zoom_extents
    puts "─"*56
    puts "벽 #{wall_ci.size}개 추출 · 코너트림 #{ctrim}회 · 지붕트림 적용"
    puts "normal 반전 교정 벽: #{flipped.empty? ? '없음':flipped.join(', ')}"
    puts "개구부 인식 #{matches.size}개(#{matches.map{|m|m[:wall_id]}.join(',')}) · 절삭성공 #{op_ok}개" +
         (op_fail.empty? ? "" : " · ★실패: #{op_fail.join(' / ')}")
    puts "되돌리기: Edit > Undo '벽 추출 v2'"
    puts "─"*56
    wall_ci.size
  rescue StandardError => e
    model.abort_operation rescue nil
    puts "실패: #{e.message}"; puts e.backtrace.first(6); raise
  end

  # ============ 전체 파이프라인 (님이 정한 순서) ============
  #   1) 코너 7000 배치  2) 벽 5000 + 창 + 코너(7000)로 벽 트림 [+박공 지붕트림]
  #   3) 지붕으로 각 코너 트림   4) 조이너리로 처마벽 트림
  #   ★ 핵심: 코너를 지붕으로 자르기 '전'에(=7000일 때) 벽을 트림해야 코너가 벽 끝을
  #     완전히 감싸 잔재가 안 생긴다. (예전엔 코너를 먼저 지붕트림해 짧아진 코너로 벽을 잘라 스파이크 남음)
  RULES_DEFAULT = "/Users/im-yongman/Downloads/BOS_scaffold/01_공통스키마/rules.json"
  CORNERS_RB     = "/Users/im-yongman/Desktop/클로드코드/place_corners_v8.rb"
  TRIMCORNERS_RB = "/Users/im-yongman/Desktop/클로드코드/trim_corners_to_roof.rb"
  def build_all(json_path, rules_path = RULES_DEFAULT)
    load CORNERS_RB;     BOS_Corners8.run(json_path)      # 1) 코너 7000 배치
    n1 = run(json_path)                                    # 2) 벽 5000 + 창 + 코너(7000)로 트림 + 박공 지붕트림
    load TRIMCORNERS_RB; TrimRoof.run                      # 3) 지붕으로 각 코너 트림
    n2 = apply_roof_joinery_profile(json_path, rules_path) # 4) 조이너리로 처마벽 트림
    n3 = frame_walls(json_path)                            # 5) 골조(플레이트·16"스터드) — 생성된 벽 기준, 개구부 반영
    puts "═"*56
    puts "전체 완료: 코너7000 → 벽5000 코너트림 → 코너 지붕트림 → 조이너리(#{n2}) → 골조(#{n3})"
    puts "═"*56
    [n1, n2, n3]
  end

  # ============ 골조 프레이밍 1단계: 플레이트 + 16" O.C. 스터드 + 더블 엔드스터드 ============
  #   확정 규칙: 부재 두께 38 · 스터드 16"O.C.(406.4mm) 왼쪽(시작점)서 첫 중심 406.4 · 코어 140
  #   세로 적층: 하플레이트 0~38 / 스터드 38~(조이너리 외측바닥−38) / 상플레이트 그 위 38 / 조이너리
  #   → 스터드 길이 = 단일 벽 내 균일. 둘레: 상=플레이트38+조이너리38=76, 좌우=더블엔드스터드76.
  #   (1단계는 개구부·분할·합판 제외. 처마벽(세로·164)만. 부재는 개별 컴포넌트 FR_###_...)
  STUD_OC_MM = 16 * 25.4     # 406.4
  MEMBER_MM  = 38.0
  ME = 38.0                  # 부재 두께(=MEMBER_MM), 프레이밍에서 짧게 사용
  HI = 6000.0                # 박공 스터드 임시 상단(지붕 클리핑 전, 용마루 4100보다 위)
  # 운송 패키지(최상위 분할 기준): 가로 2200~3000, 길이 <7000, 높이 <3300
  PKG_W_MIN=2200.0; PKG_W_MAX=3000.0; PKG_LEN_MAX=7000.0; PKG_H_MAX=3300.0

  # 박스 부재 1개(컴포넌트) 생성. 모델 루트에 만든 뒤(클리핑용) 나중에 그룹으로 묶는다.
  def make_box(ents, xlo, xhi, ylo, yhi, zlo, zhi, name)
    return nil if (zhi-zlo) <= 0.01 || (yhi-ylo) <= 0.01 || (xhi-xlo) <= 0.01
    g = ents.add_group
    f = g.entities.add_face([Geom::Point3d.new(xlo.mm, ylo.mm, zlo.mm),
                             Geom::Point3d.new(xhi.mm, ylo.mm, zlo.mm),
                             Geom::Point3d.new(xhi.mm, yhi.mm, zlo.mm),
                             Geom::Point3d.new(xlo.mm, yhi.mm, zlo.mm)])
    return nil unless f
    f.reverse! if f.normal.z < 0
    f.pushpull((zhi - zlo).mm)
    ci = g.to_component; ci.definition.name = name; ci
  end

  # (along a, z) 단면 폴리곤을 X=x0에 그려 x1까지 압출(처마 플레이트 반턱용). ptsAZ=[[a,z],..]
  def make_prism_x(ents, x0, x1, ptsAZ, name)
    return nil if (x1-x0).abs < 0.01 || ptsAZ.size < 3
    g=ents.add_group
    f=g.entities.add_face(ptsAZ.map{|a,z| Geom::Point3d.new(x0.mm, a.mm, z.mm)})
    return nil unless f
    f.reverse! if f.normal.x < 0
    f.pushpull((x1-x0).mm)
    ci=g.to_component; ci.definition.name=name; ci
  end

  # 안전 클리핑: 부재·벽을 각각 복제해 교집합 → 성공하면 원본 교체(조이너리 형상 물려받음),
  #   실패(벽 non-manifold 등)하면 원본 박스 그대로 유지(부재가 사라지지 않음).
  def clip_keep(model, member, wall_ci)
    return member unless member && (member.valid? rescue false) && wall_ci && (wall_ci.valid? rescue false)
    nm = member.definition.name
    mc = model.entities.add_instance(member.definition, member.transformation); mc.make_unique
    wc = model.entities.add_instance(wall_ci.definition, wall_ci.transformation); wc.make_unique
    res = (mc.intersect(wc) rescue nil)
    if res && (res.valid? rescue false)
      member.erase! if (member.valid? rescue false)
      res.definition.name = nm rescue nil
      res
    else
      mc.erase! if (mc.valid? rescue false)
      wc.erase! if (wc.valid? rescue false)
      member                                            # 원본 유지 (사라지지 않음)
    end
  end

  # 분할 경계 계산 (along-coord, alo..ahi 오름차순). 개구부(opens=[[o0,o1],..]) 안에서는 분할 안 함.
  #   각 패널 ≤ maxp. 경계가 개구부에 걸리면 개구부 앞(여유 mg)으로 당김.
  def split_bounds(alo, ahi, opens, maxp=3000.0, mg=120.0)
    bnds=[alo]; cur=alo; guard=0
    while (ahi-cur) > maxp && (guard+=1) < 60
      tgt = cur + maxp
      op = opens.find{|o| o[1] > cur+1.0 && o[0] < tgt-1.0}   # [cur,tgt]에 걸치는 개구부
      if op && op[0]-mg > cur+300.0
        nb = op[0]-mg                       # 개구부 앞에서 컷(개구부는 다음 패널)
      elsif op && op[1]+mg < tgt
        nb = op[1]+mg                       # 개구부가 앞머리 → 개구부 뒤에서 컷
      elsif op
        nb = [op[0]-mg, cur+300.0].max      # 어쩔 수 없으면 개구부 앞 최소
      else
        nb = tgt
      end
      nb = ahi-500.0 if nb > ahi-500.0      # 마지막 패널 너무 작지 않게
      break if nb <= cur+1.0
      bnds << nb; cur = nb
    end
    bnds << ahi
    bnds
  end

  def frame_walls(json_path)
    model = Sketchup.active_model
    walls, data = load_walls(json_path)
    ordered = order_walls(walls)
    na_of, _ = corrected_na(ordered)
    matches = match_openings(raw_openings(data), ordered)          # 개구부(벽축 vmin~vmax, sill, height)
    ops_by = Hash.new{|h,k| h[k]=[]}; matches.each{|m| ops_by[m[:wall_id]] << m}

    model.start_operation("골조 1단계", true)
    old = model.entities.grep(Sketchup::Group).select{|g| g.name.to_s =~ /\A(FRAME|PANEL)_\d/i}
    old += model.entities.grep(Sketchup::ComponentInstance).select{|c| c.definition.name.to_s =~ /\AFR_\d/i}  # 그룹화 실패 잔여
    model.entities.erase_entities(old) unless old.empty?
    model.definitions.purge_unused

    done=0; rep=[]; verr=[]; skipped=[]; pkg=[]
    ordered.each do |w|
      s=w["local_coords"][0]; e=w["local_coords"][1]
      next unless (w.dig("dimensions_mm","thickness").to_f - 164.0).abs < 0.5
      id = w["object_id"][-3,3]
      wall_ci = model.entities.grep(Sketchup::ComponentInstance).find{|c|
        c.definition.name.to_s =~ /\AWALL_#{id}(_BODY)?(#\d+)?\z/i}
      unless wall_ci; skipped << "WALL_#{id}(생성 벽 없음 → build_all 먼저)"; next; end
      bb = wall_ci.bounds
      nx = na_of[w["object_id"]][0]; ny = na_of[w["object_id"]][1]
      vertical = (s[0]-e[0]).abs < COORD_EPS                      # 세로=처마 / 가로=박공
      panels = []                                                 # 패널별 부재 목록(각각 그룹)

      if vertical
        # ── 처마벽: along=Y, 두께=X, 평평 상단. 긴 벽은 2200~3000 패널 분할 ──
        wall_x=s[0]; inner_x=wall_x-nx*164.0
        tlo=[wall_x-nx*12.0, inner_x+nx*12.0].min; thi=[wall_x-nx*12.0, inner_x+nx*12.0].max   # 코어X 140
        z_inf=z_roof(inner_x); tp_top=z_inf-76.0; tp_bot=tp_top-ME; s_top=tp_bot; s_bot=ME
        alo=bb.min.y.to_mm; ahi=bb.max.y.to_mm                    # clear span Y
        left=(nx>0) ? alo : ahi; dir=(nx>0) ? +1 : -1            # 건물외부 좌→우
        ops=ops_by[w["object_id"]]
        # 개구부 회피 분할 경계 (개구부 안에서는 분할 안 함)
        opens=ops.map{|o| [[o[:vmin],o[:vmax]].min, [o[:vmin],o[:vmax]].max]}.sort_by{|a| a[0]}
        bnds=split_bounds(alo, ahi, opens); npan=bnds.size-1
        studc=[]; k=1
        loop{ c=left+dir*STUD_OC_MM*k; break unless (c>=alo+95.0 && c<=ahi-95.0); studc<<c; k+=1; break if k>300 }
        (0...npan).each do |pi|
          b0=bnds[pi]; b1=bnds[pi+1]; pm=[]
          intL=(b0-alo).abs>=1.0; intR=(b1-ahi).abs>=1.0   # 내부 경계?
          # ── 하 플레이트: 내부경계는 90/78/12/14 반턱(dir>0: 우끝=받음 노치, 좌끝=넣음 텅) ──
          sw=12.0; bp=[[b0,0.0],[b1,0.0]]
          if intR && dir>0 then bp += [[b1,12.0],[b1-sw,26.0],[b1-sw,38.0]] else bp << [b1,38.0] end
          if intL && dir>0 then bp += [[b0-sw,38.0],[b0-sw,26.0],[b0,12.0]] else bp << [b0,38.0] end
          pm << clip_keep(model, make_prism_x(model.entities, tlo,thi, bp, "FR_#{id}_#{pi}_PLATEB"), wall_ci)
          pm << clip_keep(model, make_box(model.entities, tlo,thi, b0,b1, tp_bot,z_inf+50.0, "FR_#{id}_#{pi}_PLATET"), wall_ci)  # 상단 계단면 추출(반턱=다음단계)
          # ── 경계 스터드: 킹 38(풀). 받음/넣음은 플레이트 반턱이 담당. ──
          if intL
            pm << make_box(model.entities, tlo,thi, b0,b0+38.0, s_bot,s_top, "FR_#{id}_#{pi}_KINGL")
          else
            pm << clip_keep(model, make_box(model.entities, tlo,thi, alo,alo+76.0, s_bot,s_top, "FR_#{id}_#{pi}_ENDL"), wall_ci)
          end
          if intR
            pm << make_box(model.entities, tlo,thi, b1-38.0,b1, s_bot,s_top, "FR_#{id}_#{pi}_KINGR")
          else
            pm << clip_keep(model, make_box(model.entities, tlo,thi, ahi-76.0,ahi, s_bot,s_top, "FR_#{id}_#{pi}_ENDR"), wall_ci)
          end
          ops.each_with_index do |op,oi|
            o0=[op[:vmin],op[:vmax]].min; o1=[op[:vmin],op[:vmax]].max
            next unless o0>=b0-1.0 && o1<=b1+1.0
            z0=op[:sill].to_f; z1=z0+op[:height].to_f
            pm << make_box(model.entities, tlo,thi, o0-ME,o0, s_bot,s_top, "FR_#{id}_#{pi}_KING#{oi}L")
            pm << make_box(model.entities, tlo,thi, o1,o1+ME, s_bot,s_top, "FR_#{id}_#{pi}_KING#{oi}R")
            pm << make_box(model.entities, tlo,thi, o0,o1, z1,z1+ME, "FR_#{id}_#{pi}_HDR#{oi}")
            pm << make_box(model.entities, tlo,thi, o0,o1, z0-ME,z0, "FR_#{id}_#{pi}_SILL#{oi}")
          end
          studc.each_with_index do |c,ci|
            next unless c>b0+57.0 && c<b1-57.0                    # 경계스터드와 안 겹침
            inop=ops.find{|o| c>[o[:vmin],o[:vmax]].min && c<[o[:vmin],o[:vmax]].max}
            if inop
              z0=inop[:sill].to_f; z1=z0+inop[:height].to_f
              pm << make_box(model.entities, tlo,thi, c-19.0,c+19.0, z1+ME,s_top, "FR_#{id}_#{pi}_CU#{'%02d'%ci}")
              pm << make_box(model.entities, tlo,thi, c-19.0,c+19.0, s_bot,z0-ME, "FR_#{id}_#{pi}_CL#{'%02d'%ci}")
            else
              pm << make_box(model.entities, tlo,thi, c-19.0,c+19.0, s_bot,s_top, "FR_#{id}_#{pi}_S#{'%02d'%ci}")
            end
          end
          panels << pm
        end
        sizes=(0...npan).map{|i| (bnds[i+1]-bnds[i]).round}
        rep << "FRAME_#{id}(처마): #{npan}분할 #{sizes.inspect}mm(개구부 회피) · 스터드 #{studc.size} · 개구부 #{ops.size} · 내부경계 더블스터드(좌받음/우넣음 잠정)"
      else
        # ── 박공벽: along=X, 두께=Y, 경사 상단. (분할은 다음 단계 — 지금은 단일 패널) ──
        mem = []
        wall_y=s[1]; inner_y=wall_y-ny*164.0
        tlo=[wall_y-ny*12.0, inner_y+ny*12.0].min; thi=[wall_y-ny*12.0, inner_y+ny*12.0].max   # 코어Y 140
        alo=bb.min.x.to_mm; ahi=bb.max.x.to_mm                    # clear span X
        left=(ny>0) ? ahi : alo; dir=(ny>0) ? -1 : +1            # 건물외부 좌→우
        # 박공은 조이너리 없음 → 상단 밴드 = 플레이트 38만. 벽 ∩ (지붕−38 위) = 지붕 아래 38mm 경사 밴드.
        abv = build_offset_tool(model.entities, -ME, TOP_Z, "FR_#{id}_TMPTOOL")
        wc  = model.entities.add_instance(wall_ci.definition, wall_ci.transformation); wc.make_unique
        tpg = (wc.intersect(abv) rescue nil)
        if tpg && (tpg.valid? rescue false)
          tpg.definition.name = "FR_#{id}_PLATE_TOP" rescue nil; mem << tpg
        else
          [wc,abv].each{|x| x.erase! if x && (x.valid? rescue false)}
        end
        mem << clip_keep(model, make_box(model.entities, alo,ahi, tlo,thi, 0.0,ME, "FR_#{id}_PLATE_BOT"), wall_ci)
        # 지붕−38로 자른 벽(wlo) — 상단 경사·플레이트 밑면과 맞닿음. 엔드스터드·필드스터드 모두 여기에 클리핑.
        blw = build_offset_tool(model.entities, -ME, 0.0, "FR_#{id}_TMPB")
        wcl = model.entities.add_instance(wall_ci.definition, wall_ci.transformation); wcl.make_unique
        wlo = (wcl.intersect(blw) rescue nil)
        wlo = wlo.to_component if wlo && (wlo.is_a?(Sketchup::Group) rescue false)
        wct = wlo || wall_ci                                        # wlo 실패 시 벽으로 폴백
        # 좌우 엔드스터드(76) = wlo에서 추출 → 코너 조이너리 포함, 상단 지붕−38(플레이트 아래로 들어감)
        mem << clip_keep(model, make_box(model.entities, ahi-76.0,ahi, tlo,thi, ME, HI, "FR_#{id}_ENDSTUD_A"), wct)
        mem << clip_keep(model, make_box(model.entities, alo,alo+76.0, tlo,thi, ME, HI, "FR_#{id}_ENDSTUD_B"), wct)
        # 필드 스터드: wlo에 클리핑 → 상단 지붕 경사(플레이트 밑면과 동일 경사·정확 맞닿음)
        ns=0;k=1
        loop do
          c=left+dir*STUD_OC_MM*k
          break unless (c>=alo+95.0 && c<=ahi-95.0)
          box = make_box(model.entities, c-19.0,c+19.0, tlo,thi, ME, HI, "FR_#{id}_STUD_#{'%02d'%k}")
          mem << clip_keep(model, box, wct); ns+=1
          k+=1; break if k>300
        end
        wlo.erase! if wlo && (wlo.valid? rescue false)
        panels = [mem]
        rep << "FRAME_#{id}(박공): 필드+엔드스터드 #{ns}(상단 지붕−38 경사, 플레이트 아래)+상단38밴드(벽추출)+하플레이트 · 좌#{left.round}→우 · 분할없음(다음단계)"
      end

      # ★ 패널마다 별도 그룹 (분할이면 PANEL_###_N, 아니면 FRAME_###) + 운송패키지 사전점검
      panels.each_with_index do |pm, pi|
        pm = pm.compact.select{|m| m && (m.valid? rescue false)}
        next if pm.empty?
        gname = panels.size>1 ? "PANEL_#{id}_#{pi+1}" : "FRAME_#{id}"
        g = model.entities.add_group(pm); g.name = gname
        bpk = g.bounds
        wmm = (vertical ? (bpk.max.y-bpk.min.y) : (bpk.max.x-bpk.min.x)).to_mm  # 가로(along)
        hmm = (bpk.max.z-bpk.min.z).to_mm                                        # 높이
        lmm = [wmm, hmm].max                                                     # 길이(최대변)
        bad=[]
        bad << "가로#{wmm.round}<2200" if wmm < PKG_W_MIN-1
        bad << "가로#{wmm.round}>3000" if wmm > PKG_W_MAX+1
        bad << "높이#{hmm.round}>3300" if hmm > PKG_H_MAX+1
        bad << "길이#{lmm.round}>7000" if lmm > PKG_LEN_MAX+1
        pkg << "  #{gname}: 가로#{wmm.round}·높이#{hmm.round} #{bad.empty? ? '패키지OK ✅' : '★'+bad.join(',')}"
      end
      done+=1
    end

    model.commit_operation; model.active_view.zoom_extents
    puts "─"*56
    puts "골조: 벽 #{done}개 → 각 FRAME_### 그룹 (처마=평평·균일 / 박공=경사·클리핑, 생성 벽 기준)"
    rep.each{|r| puts "  #{r}"}
    puts "── 운송패키지 점검(가로 2200~3000·높이<3300·길이<7000) ──"
    pkg.each{|r| puts r}
    puts "건너뜀: #{skipped.join(', ')}" unless skipped.empty?
    puts "검증: 스터드길이 균일(처마) #{verr.empty? ? 'OK ✅' : '★'+verr.join(' / ')} · 부재 #{ME.to_i} · 16\"OC(#{STUD_OC_MM.round(1)}) · 왼쪽=건물외부 좌→우"
    puts "되돌리기: Edit > Undo '골조 1단계'"
    puts "─"*56
    done
  rescue StandardError => e
    model.abort_operation rescue nil
    puts "실패: #{e.message}"; puts e.backtrace.first(6); raise
  end

  # ============ v3: 벽-지붕 조이너리 밴드 분리 (split_roof_joinery) ============
  # rules.json roof.joinery.wall_side_leg_mm(76, confirmed) 를 읽어 지붕면에서 z로 76 내린 선으로
  # 각 벽을 상단 밴드(_JOINERY_TOP)와 몸통(_BODY)으로 분리. 지붕도구와 완전 동일 방식.

  def read_wall_side_leg(rules_path)
    r = JSON.parse(File.read(rules_path))
    rule = r.dig("rules", "roof.joinery.wall_side_leg_mm")
    raise "rules.json에 roof.joinery.wall_side_leg_mm 없음" unless rule
    raise "wall_side_leg_mm status=#{rule['status'].inspect} (confirmed 아님) — 추측 금지, 중단" unless rule["status"] == "confirmed"
    v = rule["value_mm"]; raise "value_mm 없음" unless v
    v.to_f
  end

  # 지붕면을 z_off 만큼 평행이동한 선 기준, cap_z 쪽 반공간을 채운 통짜 도구
  def build_offset_tool(ents, z_off, cap_z, name)
    xz = [[XMIN, z_roof(XMIN)+z_off], [RIDGE_X, RIDGE_Z+z_off], [XMAX, z_roof(XMAX)+z_off],
          [XMAX, cap_z], [XMIN, cap_z]]
    g = ents.add_group
    f = g.entities.add_face(xz.map{|x,z| Geom::Point3d.new(x.mm, YMIN.mm, z.mm)})
    raise "밴드도구 면 실패" unless f
    f.reverse! if f.normal.y < 0
    f.pushpull((YMAX-YMIN).mm)
    i = g.to_component; i.definition.name = name; i
  end

  def rename_part(ent, name)
    return false unless ent && (ent.valid? rescue false)
    ent.name = name rescue nil
    if ent.is_a?(Sketchup::Group)
      ci = ent.to_component; ci.definition.name = name rescue nil
    elsif ent.is_a?(Sketchup::ComponentInstance)
      ent.definition.name = name rescue nil
    end
    true
  end

  def split_roof_joinery(json_path, rules_path)
    model = Sketchup.active_model
    leg = read_wall_side_leg(rules_path)     # 76mm, confirmed 아니면 여기서 raise

    walls = model.entities.grep(Sketchup::ComponentInstance).select{|c| c.definition.name.to_s =~ /\AWALL_\d+\z/i}
    raise "분리할 WALL_### 컴포넌트 없음 (ExtractWalls.run 먼저 실행)" if walls.empty?

    model.start_operation("조이너리 밴드 분리", true)
    old = model.entities.grep(Sketchup::ComponentInstance).select{|c| c.definition.name.to_s =~ /_JOINERY_TOP\z|_BODY\z/i}
    model.entities.erase_entities(old) unless old.empty?
    model.definitions.purge_unused

    above = build_offset_tool(model.entities, -leg, TOP_Z,   "JOIN_ABOVE_TOOL")   # 지붕-76 위
    below = build_offset_tool(model.entities, -leg, -1000.0, "JOIN_BELOW_TOOL")   # 지붕-76 아래

    done = 0; fail = []
    walls.each do |w|
      base = w.definition.name.to_s
      begin
        w2 = model.entities.add_instance(w.definition, w.transformation); w2.make_unique  # 밴드용 독립 복제
        band = below.trim(w2)        # 지붕-76 아래 제거 → 상단 76mm 밴드
        body = above.trim(w)         # 지붕-76 위 제거 → 몸통
        rename_part(band, "#{base}_JOINERY_TOP")
        rename_part(body, "#{base}_BODY")
        (band && body) ? done += 1 : fail << base
      rescue StandardError => e
        fail << "#{base}(#{e.message})"
      end
    end
    above.erase!; below.erase!

    model.commit_operation; model.active_view.zoom_extents
    puts "─"*56
    puts "조이너리 밴드 분리: #{done}/#{walls.size}개 벽 → 각각 _JOINERY_TOP(#{leg.to_i}mm) + _BODY"
    puts "★실패: #{fail.join(', ')}" unless fail.empty?
    puts "wall_side_leg_mm=#{leg}(rules.json confirmed) · 되돌리기: Edit > Undo '조이너리 밴드 분리'"
    puts "─"*56
    done
  rescue StandardError => e
    model.abort_operation rescue nil
    puts "실패: #{e.message}"; puts e.backtrace.first(6); raise
  end

  # ============ v3(정밀): 벽-지붕 조이너리 정밀 단면 (apply_roof_joinery_profile) ============
  # DXF 15정점 단면을 처마벽(세로벽 001/003/005/007)에 스윕해 도구화 → WALL_###와 교집합.
  #   real_x(u)=wall_x - nx*(u+164), real_z(v)=z_roof(wall_x)-76+v, y는 벽 구간+여유로 압출.
  def apply_roof_joinery_profile(json_path, rules_path)
    model = Sketchup.active_model
    leg = read_wall_side_leg(rules_path)     # 76 (confirmed 아니면 raise)
    walls, _ = load_walls(json_path)
    ordered = order_walls(walls)
    na_of, _ = corrected_na(ordered)

    model.start_operation("정밀 조이너리 단면", true)
    old = model.entities.grep(Sketchup::ComponentInstance).select{|c|
      n=c.definition.name.to_s; n =~ /\AWALL_\d+_(BODY|JOINERY)\z/i || n =~ /_WITH_JOINERY\z/i ||
      n =~ /\AROOF_JOINERY_(NOTCH_)?TOOL_/i || n =~ /\A_BODYBOX_/i || n =~ /\A_JOINERY_CAP_/i}
    model.entities.erase_entities(old) unless old.empty?
    model.definitions.purge_unused

    done=0; skipped=[]; fail=[]
    ordered.each do |w|
      s=w["local_coords"][0]; e=w["local_coords"][1]
      unless (s[0]-e[0]).abs < COORD_EPS                       # §4: 세로 벽(처마벽)만
        skipped << "#{w['object_id']}(세로아님)"; next
      end
      t = w.dig("dimensions_mm","thickness").to_f
      raise "벽 #{w['object_id']} 두께 #{t}mm != #{JOINERY_DXF_THICKNESS_MM} — 이 도면 단면 적용불가(추측금지, 중단)" \
        if (t-JOINERY_DXF_THICKNESS_MM).abs > 0.5
      wid = "WALL_#{w['object_id'][-3,3]}"
      # 온전한 벽만(#N 접미어 허용, split된 _BODY/_JOINERY_TOP은 제외)
      wall_ci = model.entities.grep(Sketchup::ComponentInstance).find{|c|
        c.definition.name.to_s.sub(/#\d+\z/,'') == wid}
      unless wall_ci
        split_exists = model.entities.grep(Sketchup::ComponentInstance).any?{|c| c.definition.name.to_s =~ /\A#{wid}_(BODY|JOINERY_TOP)/i}
        skipped << "#{wid}(#{split_exists ? 'split됨→ExtractWalls.run 재실행 필요' : '모델에없음'})"; next
      end

      wall_x = s[0]; nx = na_of[w["object_id"]][0]
      inner_x = wall_x - nx*164.0                 # 벽 내측면 x
      # 변곡점(정점2) = 내부에서 벽·지붕이 만나는 오목 코너 = 내측면에서의 지붕높이 z_roof(inner_x).
      #   (지붕 경사라 내측면 쪽이 외측면보다 높음. 76mm는 단면 정점에 포함 — 이중차감 금지.)
      z_inf = z_roof(inner_x)
      y0 = [s[1],e[1]].min - 50.0; y1 = [s[1],e[1]].max + 50.0
      pts = JOINERY_PROFILE_UV.map{|u,v| Geom::Point3d.new((wall_x - nx*(u+164.0)).mm, y0.mm, (z_inf+v).mm)}
      g = model.entities.add_group
      f = g.entities.add_face(pts)
      unless f; fail << "#{wid}(면실패)"; (g.erase! rescue nil); next; end
      f.reverse! if f.normal.y < 0
      f.pushpull((y1-y0).mm)
      tool = g.to_component; tool.definition.name = "#{wid}_JOINERY"   # 조이너리 부재(유지)
      # ★ 벽 몸통을 조이너리 바닥선(계단면 v3~v9)으로 캡 → 조이너리 위 잔재(≈3038~5000) 전부 제거.
      #   벽 top = 계단면(텅 포함)이라 조이너리와 교합. 캡은 벽만 자르고 조이너리(tool)는 손 안 댐.
      #   옆면 ±50로 coplanar 슬리버 방지. (코너는 7000일 때 이미 벽을 감싸 트림돼 잔재 없음)
      body = cap_wall_to_joinery(model, wall_ci, wall_x, nx, z_inf, y0, y1)
      if body && (body.valid? rescue false)
        rename_part(body, "#{wid}_BODY")                 # 계단면으로 캡된 벽(잔재 제거)
        rename_part(tool, "#{wid}_JOINERY")              # 조이너리 부재(유지)
        done += 1
      else
        tool.erase! if (tool.valid? rescue false)
        fail << "#{wid}(캡 실패)"
      end
    end

    # 진단: 모델의 모든 컴포넌트 이름 + z높이(잔재/사라짐 원인 파악)
    puts "── 모델 컴포넌트(이름 : z높이mm) ──"
    model.entities.grep(Sketchup::ComponentInstance).sort_by{|c| c.definition.name.to_s}.each{|c|
      bb=c.bounds; puts "  #{c.definition.name} : z #{(bb.min.z.to_mm).round} ~ #{(bb.max.z.to_mm).round}"}
    puts "──────────────────────────"

    model.commit_operation; model.active_view.zoom_extents
    puts "─"*56
    puts "조이너리 부재 얹기: #{done}개 처마벽 → WALL_###_JOINERY(별도) · 벽 몸통 WALL_###는 run에서 계단면 캡됨"
    puts "범위밖: #{skipped.join(', ')}" unless skipped.empty?
    puts "★실패: #{fail.join(', ')}" unless fail.empty?
    puts "단면=DXF 15정점(35° 전용), leg=#{leg} · 벽 캡=코너트림 前(짧은 벽=잔재없음), 조이너리 바닥=벽 top 일치"
    puts "─"*56
    done
  rescue StandardError => e
    model.abort_operation rescue nil
    puts "실패: #{e.message}"; puts e.backtrace.first(6); raise
  end
end
