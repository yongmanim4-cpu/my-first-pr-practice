# frozen_string_literal: true
#
# test_on_test01.rb — test_01.skp 위에서 코너 라이브러리 배치 end-to-end 테스트
# ---------------------------------------------------------------------------
# 이 스크립트 하나로:
#   1. v1.1 지시서(원 도면 절대값)의 좌표로 LIB_OUT_LEG_A/B, LIB_IN_LEG_A/B
#      컴포넌트 4개를 그려서(없으면) 높이 7000mm 기둥으로 만든다.
#   2. test_01 의 코너 8개(다리 16개)를 v1.1 §7 최종 표(회전+반전)와
#      v1 §6 기준점(inner_x, inner_y)으로 배치한다.
#   3. 결과 요약을 Ruby Console 에 출력하고 화면을 zoom extents.
#
# 실행(SketchUp Ruby Console 에 그대로 붙여넣기):
#   load '/Users/im-yongman/Desktop/클로드코드/test_on_test01.rb'
#
# 안전: 모델을 저장하지 않는다. 되돌리려면 Edit > Undo("코너 배치 테스트") 한 번.
# 이미 배치돼 있으면 먼저 지우고 다시 깔끔하게 배치한다(반복 실행 안전).
# ---------------------------------------------------------------------------

module Test01
  HEIGHT_MM   = 7000.0   # v1.1 §1: 7000mm pushpull
  TOP_GROUP   = "TEST01_CORNERS"

  # ── v1.1 §2~5: 각 라이브러리 profile (닫힌 폴리곤, mm, 원점=안쪽 꼭짓점) ──
  PROFILES = {
    "LIB_OUT_LEG_A" => [[0,0],[548,0],[548,117],[561,117],[575,106],[586,106],[586,208],[208,208]],
    "LIB_OUT_LEG_B" => [[208,-208],[586,-208],[586,-106],[575,-106],[561,-118],[548,-118],[548,0],[0,0]],
    "LIB_IN_LEG_A"  => [[208,-208],[548.29,-208],[548,-91],[561,-91],[575,-102],[586,-102],[586,0],[585,0],[0,0]],
    "LIB_IN_LEG_B"  => [[0,0],[585.96,0],[585.96,102],[574.96,102],[560.96,90],[547.96,90],[547.96,208],[208,208]],
  }.freeze

  LIB = {
    "outcorner" => { "a" => "LIB_OUT_LEG_A", "b" => "LIB_OUT_LEG_B" },
    "incorner"  => { "a" => "LIB_IN_LEG_A",  "b" => "LIB_IN_LEG_B"  },
  }.freeze

  # ── test_01 코너 8개: inner=v1 §6, 회전/반전=v1.1 §7 (프로그램 16/16 검증본) ──
  # [part_id, type, inner_x, inner_y, rot_a_deg, mirror_a, rot_b_deg, mirror_b]
  CORNERS = [
    ["c-wl1-wf1", "outcorner", -2914.45, 2888.40,  -90.0, true,    0.0, false],
    ["c-wf1-wl2", "incorner",  -1914.45, 2888.40, -180.0, true,   90.0, false],
    ["c-wl2-wb1", "incorner",  -1914.45, 4013.04,  -90.0, false, 180.0, true ],
    ["c-wb1-wl3", "outcorner", -2914.45, 4013.04,    0.0, false,  90.0, true ],
    ["c-wl3-wb2", "outcorner", -2914.45, 6771.93,  -90.0, true,    0.0, true ],
    ["c-wb2-wr1", "outcorner",   757.55, 6771.93, -180.0, true,  -90.0, true ],
    ["c-wr1-wf2", "outcorner",   757.55,   99.93,   90.0, true,  180.0, true ],
    ["c-wf2-wl1", "outcorner", -2914.45,   99.93,    0.0, true,   90.0, true ],
  ].freeze

  module_function

  # v1.1 §2~5 좌표로 컴포넌트 정의를 만들고 7000mm 기둥으로 세운다(없을 때만).
  def ensure_library(model)
    made = []
    PROFILES.each do |name, pts|
      next if model.definitions[name] # 이미 소장님이 그려두셨으면 그대로 사용
      defn = model.definitions.add(name)
      poly = pts.map { |x, y| Geom::Point3d.new(x.mm, y.mm, 0) }
      face = defn.entities.add_face(poly)
      # profile 을 항상 +Z 로 세운다(면 노멀 방향에 상관없이).
      dist = (face.normal.z >= 0 ? HEIGHT_MM : -HEIGHT_MM).mm
      face.pushpull(dist)
      made << name
    end
    made
  end

  # v1 §4.3: final = move * rotate * mirror  (오른쪽부터 = 반전→회전→이동)
  def leg_transform(inner_x, inner_y, rotate_deg, mirror)
    t_mirror = mirror ? Geom::Transformation.scaling(ORIGIN, 1, -1, 1) : Geom::Transformation.new
    t_rotate = Geom::Transformation.rotation(ORIGIN, Z_AXIS, rotate_deg.degrees)
    t_move   = Geom::Transformation.translation([inner_x.mm, inner_y.mm, 0])
    t_move * t_rotate * t_mirror
  end

  def clear_previous(model)
    old = model.entities.grep(Sketchup::Group).select { |g| g.name == TOP_GROUP }
    model.entities.erase_entities(old) unless old.empty?
  end

  def run
    model = Sketchup.active_model
    unless model.path.to_s.downcase.end_with?("test_01.skp")
      UI.messagebox("현재 활성 모델이 test_01.skp 가 아닙니다.\n열려 있는 모델: #{model.path.inspect}\n그래도 진행하려면 이 줄의 guard 를 지우세요.")
      return
    end

    model.start_operation("코너 배치 테스트", true)
    made = ensure_library(model)
    clear_previous(model)

    top = model.entities.add_group
    top.name = TOP_GROUP
    placed = 0

    CORNERS.each do |part_id, type, ix, iy, ra, ma, rb, mb|
      lib = LIB[type]
      corner = top.entities.add_group
      corner.name = part_id

      %w[a b].each do |which|
        defn = model.definitions[lib[which]]
        rot  = which == "a" ? ra : rb
        mir  = which == "a" ? ma : mb
        inst = corner.entities.add_instance(defn, leg_transform(ix, iy, rot, mir))
        inst.name = "#{part_id}-leg#{which.upcase}"
        placed += 1
      end
    end

    model.commit_operation
    model.active_view.zoom_extents

    puts "─" * 60
    puts "라이브러리 생성: #{made.empty? ? '(이미 존재, 그대로 사용)' : made.join(', ')}"
    puts "코너 #{CORNERS.length}개 / 다리 #{placed}개 배치 완료 → 그룹 '#{TOP_GROUP}'"
    puts "높이: #{HEIGHT_MM.to_i}mm (v1.1 기준)"
    puts "되돌리기: Edit > Undo '코너 배치 테스트'"
    puts "─" * 60
  end
end

Test01.run
