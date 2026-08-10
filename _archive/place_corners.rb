# frozen_string_literal: true
#
# place_corners.rb — 코너 라이브러리 배치 (지시서 v1, 3~5장)
# ---------------------------------------------------------------------------
# 이 스크립트가 하는 일은 딱 세 가지다(지시서 0장).
#   1. 각 코너의 안쪽 꼭짓점(기준점)을 계산한다.               → CornerMath.inner_point
#   2. 코너에 맞는 라이브러리 다리를 회전·반전·이동한다.        → CornerMath.leg_transform / SketchUp Transformation
#   3. 배치된 다리를 높이 6000mm 기둥으로 밀어 올려 그룹으로 묶는다. → Placer#place_corner
#
# 지붕 트림/조이너리/자재산출은 이번 단계 범위가 아니다(지시서 7장).
#
# ── 입력 스키마 (shop_drawing_3d.json 가정) ──────────────────────────────────
# 지시서 2장이 요구하는 값(벽당 local_coords / outward_normal_xy / thickness_mm)을
# 코너 단위로 묶어 아래 형태로 읽는다. 벽 리스트(cyclic)에서 직접 코너를 만들고
# 싶으면 CornerMath.corners_from_walls 를 대신 쓰면 된다.
#
#   {
#     "corners": [
#       {
#         "part_id": "c-wl1-wf1",
#         "type":    "outcorner",              # "outcorner" | "incorner"
#         "wall_a": { "local_coords": [[x0,y0],[x1,y1]],
#                     "outward_normal_xy": [nx,ny], "thickness_mm": 208 },
#         "wall_b": { "local_coords": [[x0,y0],[x1,y1]],
#                     "outward_normal_xy": [nx,ny], "thickness_mm": 208 }
#       }
#     ]
#   }
#
# 코너 타입(in/out)은 corner_engine.py 가 이미 분류한 값을 그대로 신뢰한다.
# ---------------------------------------------------------------------------

require "json"

module Corners
  # v1.1 §1: 라이브러리 컴포넌트는 7000mm 로 만든다.
  # 주의(v1↔v1.1 충돌): v1.1 은 컴포넌트를 "그릴 때 이미" 7000 으로 pushpull 해서
  # 저장한다고 규정한다. 그 경우 이 배치 단계는 높이를 다시 주면 안 되고 인스턴스만
  # 놓아야 한다 → BUILD_EXTRUDES=false. v1 배치 지시서처럼 profile 만 저장했고 배치에서
  # 높이를 준다면 BUILD_EXTRUDES=true 로 둔다.
  HEIGHT_MM      = 7000.0
  BUILD_EXTRUDES = false    # v1.1 기본: 컴포넌트가 이미 3D
  COORD_EPS_MM   = 1.0      # 지시서 3장: 두 벽 공유 꼭짓점 허용 오차

  # 컴포넌트 이름 매핑 (지시서 1장 표)
  LIB_NAMES = {
    "outcorner" => { "a" => "LIB_OUT_LEG_A", "b" => "LIB_OUT_LEG_B" },
    "incorner"  => { "a" => "LIB_IN_LEG_A",  "b" => "LIB_IN_LEG_B"  },
  }.freeze

  # v1.1 §7: 최종 반전 표는 v1 §4.2 순수 공식과 라이브러리별 두께 방향이 XOR 된 값이다.
  # v1.1 실제 좌표에서 두께(단면)가 -Y 쪽에 그려진 컴포넌트: OUT_LEG_B, IN_LEG_A.
  #   ⇒ leg_a 는 incorner 일 때, leg_b 는 outcorner 일 때 공식 결과를 한 번 더 뒤집는다.
  # 이 보정으로 8개 코너 전부 v1.1 §7 최종 표와 일치한다.

  # ---------------------------------------------------------------------------
  # 순수 수학 (SketchUp 없이도 검증 가능 — 지시서 6장 표 대조용)
  # ---------------------------------------------------------------------------
  module CornerMath
    module_function

    def sub(p, q)
      [p[0] - q[0], p[1] - q[1]]
    end

    def dot(u, v)
      u[0] * v[0] + u[1] * v[1]
    end

    def rot90(v)                                # 반시계 90도 (지시서 4.2)
      [-v[1], v[0]]
    end

    def normalize(v)
      len = Math.hypot(v[0], v[1])
      raise "zero-length wall direction" if len < 1e-9
      [v[0] / len, v[1] / len]
    end

    # 지시서 3장: 안쪽 꼭짓점(다리a·다리b 공통 배치 원점)
    def inner_point(wall_a, wall_b)
      outer_a = wall_a["local_coords"][1]
      outer_b = wall_b["local_coords"][0]
      gap = Math.hypot(outer_a[0] - outer_b[0], outer_a[1] - outer_b[1])
      if gap > COORD_EPS_MM
        raise "corner mismatch: wall_a end #{outer_a} != wall_b start #{outer_b} (gap #{gap.round(3)}mm)"
      end

      na = wall_a["outward_normal_xy"]
      nb = wall_b["outward_normal_xy"]
      ta = wall_a["thickness_mm"].to_f
      tb = wall_b["thickness_mm"].to_f

      [ outer_a[0] - na[0] * ta - nb[0] * tb,
        outer_a[1] - na[1] * ta - nb[1] * tb,
        0.0 ]
    end

    # 지시서 4장: 한 다리(a 또는 b)의 회전각·반전 여부
    #   which: "a" → arm = -ua,  "b" → arm = ub
    def leg_transform(wall, which)
      u = normalize(sub(wall["local_coords"][1], wall["local_coords"][0]))
      arm = which == "a" ? [-u[0], -u[1]] : u
      n   = wall["outward_normal_xy"]

      rotate_deg = Math.atan2(arm[1], arm[0]) * 180.0 / Math::PI
      mirror     = dot(rot90(arm), n) < 0.0   # 지시서 4.2
      { rotate_deg: rotate_deg, mirror: mirror }
    end

    # 한 코너의 전체 계산 결과(검증 표와 같은 필드).
    def solve(corner)
      wa = corner["wall_a"]
      wb = corner["wall_b"]
      ip = inner_point(wa, wb)
      ta = leg_transform(wa, "a")
      tb = leg_transform(wb, "b")
      # v1.1 §7 보정: 라이브러리 두께 방향(-Y) XOR (위 상수 주석 참고)
      flip_a = corner["type"] == "incorner"
      flip_b = corner["type"] == "outcorner"
      {
        part_id:  corner["part_id"],
        type:     corner["type"],
        inner_x:  ip[0], inner_y: ip[1],
        rotate_a: ta[:rotate_deg], mirror_a: ta[:mirror] ^ flip_a,
        rotate_b: tb[:rotate_deg], mirror_b: tb[:mirror] ^ flip_b,
      }
    end

    # 벽 리스트(cyclic)에서 코너를 생성하고 싶을 때의 보조 (지시서 2장).
    # wall[i].end == wall[i+1].start 를 전제로 인접쌍을 코너로 묶는다.
    # type 은 여기서 결정하지 않으므로 호출부에서 채워 넣어야 한다.
    def corners_from_walls(walls)
      n = walls.length
      (0...n).map do |i|
        a = walls[i]
        b = walls[(i + 1) % n]
        { "part_id" => "c-#{a['name']}-#{b['name']}",
          "type"    => nil,
          "wall_a"  => a, "wall_b" => b }
      end
    end
  end

  # ---------------------------------------------------------------------------
  # SketchUp 지오메트리 배치 (모델이 열려 있을 때만 동작)
  # ---------------------------------------------------------------------------
  class Placer
    def initialize(model = Sketchup.active_model)
      @model = model
      @ents  = model.active_entities
    end

    def place_all(corners)
      @model.start_operation("코너 라이브러리 배치", true)
      groups = corners.map { |c| place_corner(c) }
      @model.commit_operation
      groups
    rescue StandardError => e
      @model.abort_operation
      raise e
    end

    # 코너 하나 → legA/legB 그룹 두 개 → 상위 그룹(part_id) (지시서 5장)
    def place_corner(corner)
      sol     = CornerMath.solve(corner)
      lib     = LIB_NAMES.fetch(corner["type"]) { raise "unknown corner type: #{corner['type'].inspect}" }
      part_id = corner["part_id"]

      leg_a = build_leg(lib["a"], "#{part_id}-legA",
                        sol[:inner_x], sol[:inner_y], sol[:rotate_a], sol[:mirror_a])
      leg_b = build_leg(lib["b"], "#{part_id}-legB",
                        sol[:inner_x], sol[:inner_y], sol[:rotate_b], sol[:mirror_b])

      # 코너 단위로 켜고 끄기 편하게 상위 그룹으로 묶음 (지시서 5.6, 권장사항)
      parent = @ents.add_group([leg_a, leg_b])
      parent.name = part_id
      parent
    end

    private

    # 라이브러리 profile 을 복사→6000 pushpull→변환 적용한 그룹 하나 생성.
    def build_leg(defn_name, group_name, inner_x, inner_y, rotate_deg, mirror)
      defn = @model.definitions[defn_name]
      raise "library component not found: #{defn_name}" if defn.nil?

      group = @ents.add_group
      group.name = group_name

      # 정의의 profile 을 그룹 안에 실제 지오메트리로 풀어 넣는다(지시서 5.2).
      inst = group.entities.add_instance(defn, Geom::Transformation.new)
      inst.explode

      # 평평한 profile 을 Z 방향으로 밀어 기둥화(지시서 5.3).
      # v1.1 처럼 컴포넌트가 이미 3D 면 BUILD_EXTRUDES=false 로 두어 건너뛴다.
      if BUILD_EXTRUDES
        group.entities.grep(Sketchup::Face).each do |face|
          next unless face.normal.parallel?(Z_AXIS)  # z=0 평면의 profile 면만
          dist = face.normal.z >= 0 ? HEIGHT_MM : -HEIGHT_MM  # 항상 +Z 로 올라가게
          face.pushpull(dist)
        end
      end

      group.transform!(leg_world_transform(inner_x, inner_y, rotate_deg, mirror))
      group
    end

    # 지시서 4.3: final = move * rotate * mirror  (오른쪽부터 = 반전→회전→이동)
    def leg_world_transform(inner_x, inner_y, rotate_deg, mirror)
      t_mirror = mirror ? Geom::Transformation.scaling(ORIGIN, 1, -1, 1) : Geom::Transformation.new
      t_rotate = Geom::Transformation.rotation(ORIGIN, Z_AXIS, rotate_deg.degrees)
      t_move   = Geom::Transformation.translation([inner_x, inner_y, 0])
      t_move * t_rotate * t_mirror
    end
  end

  module_function

  # JSON 파일을 읽어 배치 실행 (SketchUp 안에서 호출).
  def run(json_path)
    data    = JSON.parse(File.read(json_path))
    corners = data.fetch("corners")
    Placer.new.place_all(corners)
  end

  # SketchUp 없이 계산 결과만 표로 출력 — 지시서 6장 표와 대조용.
  # 실행:  ruby place_corners.rb verify shop_drawing_3d.json
  def verify(json_path)
    data    = JSON.parse(File.read(json_path))
    corners = data.fetch("corners")
    fmt = "%-12s %-10s %10s %10s %8s %8s %8s %8s"
    puts format(fmt, "part_id", "type", "inner_x", "inner_y",
                "rot_a", "mir_a", "rot_b", "mir_b")
    corners.each do |c|
      s = CornerMath.solve(c)
      puts format(fmt, s[:part_id], s[:type],
                  s[:inner_x].round(2), s[:inner_y].round(2),
                  format("%.2f", s[:rotate_a]), s[:mirror_a],
                  format("%.2f", s[:rotate_b]), s[:mirror_b])
    end
  end
end

# CLI: SketchUp 밖에서 verify 만 지원(순수 수학이라 검증 가능).
if __FILE__ == $PROGRAM_NAME
  cmd, path = ARGV
  case cmd
  when "verify" then Corners.verify(path || "shop_drawing_3d.json")
  else
    warn "usage: ruby place_corners.rb verify <shop_drawing_3d.json>"
    warn "(배치(run)는 SketchUp 안에서 Corners.run(path) 로 호출하세요.)"
    exit 1
  end
end
