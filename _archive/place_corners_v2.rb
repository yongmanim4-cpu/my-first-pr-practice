# -*- coding: utf-8 -*-
# place_corners_v2.rb — v2 통짜 코너 라이브러리 생성 + test_01 8개 코너 배치
# ---------------------------------------------------------------------------
# 확정 정의 문서: 아웃코너_정의.md / 인코너_정의.md 참조. ("정상 배열" 도면 기준)
#   - 아웃코너 = 볼록 코너, 배치 PIVOT = (0,0)     → 팔 586 노출
#   - 인코너   = 오목 코너, 배치 PIVOT = (208,208) → 팔 378 노출 (586-208)
#   - 한 벽(예 1000)에서 586+378=964, 조인트 36 남기고 겹침 없이 맞물림.
#   - out/in 판정은 (실파이프라인 연결 시) 각 벽 outward_normal로 자동. 지금은 test_01 확정표.
#
# v2 방식: 코너 하나당 통짜 폴리곤 1개(LIB_OUTCORNER / LIB_INCORNER), 다리 분리 없음.
# 배치는 순수 회전만(반전 0) + 이동. 각 코너 = 컴포넌트 인스턴스 1개 = 하나의 솔리드.
#
# 실행(SketchUp Ruby Console 에 붙여넣고 Enter):
#   load '/Users/im-yongman/Desktop/클로드코드/place_corners_v2.rb'
#
# 안전: 모델 저장 안 함. 되돌리기 = Edit > Undo "v2 코너 배치". 반복 실행 안전(이전 배치 자동 삭제).
# 확인 포인트: 코너 8곳 각각 통짜 1개인지 / 팔이 벽 따라 옆 코너로 뻗는지 / 노치 인코너 2개.
# ---------------------------------------------------------------------------
module CornerV2
  HEIGHT_MM = 7000.0
  TOP_GROUP = "TEST01_CORNERS_V2"

  # 제작 지시서 v2 §2~3 좌표 그대로 (원점 = 안쪽 꼭짓점)
  OUTCORNER_PTS = [
    [208,208],[586,208],[586,106],[575,106],[561,118],[548,118],[548,0],[0,0],
    [0,548],[117,548],[117,561],[106,575],[106,586],[208,586]
  ].freeze
  INCORNER_PTS = [
    [0,585],[0,0],[585.96,0],[585.96,102],[574.96,102],[560.96,90],[547.96,90],
    [547.96,208],[208,208],[208,548.29],[91,548],[91,561],[102,575],[102,586],[0,586]
  ].freeze

  # 배치 규칙(확정 — "정상 배열" 도면 기준): 코너 조각의 PIVOT을 내벽 변곡점 V에 일치.
  #   조각 팔의 벽 노출길이가 PIVOT 위치로 정해진다:
  #     PIVOT=(0,0)     → 팔이 V에서 586 노출  (= 아웃코너)
  #     PIVOT=(208,208) → 팔이 V에서 586-208=378 노출  (= 인코너)
  #   한 벽(1000)에서 아웃586 + 인378 = 964, 36mm 조인트 남기고 맞물림(겹침 없음).
  #   회전만(반전 0). 변환: translate(V) * rotate(deg) * translate(-PIVOT).
  PIVOT = { out: [0, 0], in: [208, 208] }.freeze

  # part_id, 타입, V_x, V_y(안쪽 꼭짓점 inner_x/inner_y), 회전각(도)
  CORNERS = [
    ["c-wl1-wf1", :out, -2914.45, 2888.40, -90],
    ["c-wf1-wl2", :in,  -1914.45, 2888.40,  90],
    ["c-wl2-wb1", :in,  -1914.45, 4013.04, 180],
    ["c-wb1-wl3", :out, -2914.45, 4013.04,   0],
    ["c-wl3-wb2", :out, -2914.45, 6771.93, -90],
    ["c-wb2-wr1", :out,   757.55, 6771.93, 180],
    ["c-wr1-wf2", :out,   757.55,   99.93,  90],
    ["c-wf2-wl1", :out, -2914.45,   99.93,   0],
  ].freeze

  module_function

  def ensure_library(model)
    made = []
    { "LIB_OUTCORNER" => OUTCORNER_PTS, "LIB_INCORNER" => INCORNER_PTS }.each do |name, pts|
      next if model.definitions[name]
      g = model.entities.add_group
      face = g.entities.add_face(pts.map { |x, y| Geom::Point3d.new(x.mm, y.mm, 0) })
      raise "면 생성 실패: #{name}" unless face
      face.reverse! if face.normal.z < 0
      face.pushpull(HEIGHT_MM.mm)
      inst = g.to_component
      inst.definition.name = name
      inst.erase!   # 정의만 모델에 남기고, 원점의 임시 인스턴스는 제거(배치본만 보이게)
      made << name
    end
    made
  end

  def clear_previous(model)
    old = model.entities.grep(Sketchup::Group).select { |x| x.name == TOP_GROUP }
    model.entities.erase_entities(old) unless old.empty?
  end

  def run
    model = Sketchup.active_model
    unless model.path.to_s.downcase.end_with?("test_01.skp")
      UI.messagebox("활성 모델이 test_01.skp 가 아닙니다.\n열린 모델: #{model.path.inspect}\ntest_01 창을 앞으로 두고 다시 실행하세요.")
      return
    end

    model.start_operation("v2 코너 배치", true)
    made = ensure_library(model)
    clear_previous(model)

    top = model.entities.add_group
    top.name = TOP_GROUP

    CORNERS.each do |part_id, type, ix, iy, deg|
      defn = model.definitions[type == :out ? "LIB_OUTCORNER" : "LIB_INCORNER"]
      px, py = PIVOT[type]
      # PIVOT(볼록꼭짓점/오목팔꿈치)을 기준선 꼭짓점 V(ix,iy)에 정확히 올린다.
      t = Geom::Transformation.translation([ix.mm, iy.mm, 0]) *
          Geom::Transformation.rotation(ORIGIN, Z_AXIS, deg.degrees) *
          Geom::Transformation.translation([-px.mm, -py.mm, 0])
      corner = top.entities.add_group          # 코너 1개 = 그룹 1개(솔리드 통짜)
      inst = corner.entities.add_instance(defn, t)
      inst.name = part_id
      corner.name = part_id
    end

    model.commit_operation
    model.active_view.zoom_extents

    puts "─" * 56
    puts "라이브러리: #{made.empty? ? '(이미 존재)' : made.join(', ')}"
    puts "코너 #{CORNERS.length}개 통짜 배치 완료 (아웃 6 / 인 2, 반전 0) → 그룹 '#{TOP_GROUP}'"
    puts "높이 #{HEIGHT_MM.to_i}mm · 되돌리기: Edit > Undo 'v2 코너 배치'"
    puts "─" * 56
  end
end

CornerV2.run
