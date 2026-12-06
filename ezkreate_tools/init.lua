print("[EzKreate Tools] loading")

local registeredTools = {}

local function register(kind: string, spec)
    local ok, err = pcall(function()
        if kind == "operator" then
            plugin:Operator(spec)
        else
            plugin:Tool(spec)
        end
    end)
    if ok then
        if kind == "tool" then
            registeredTools[spec.Id] = true
        end
    else
        print("[EzKreate Tools] " .. kind .. " " .. tostring(spec.Id) .. " failed: " .. tostring(err))
    end
end

local WEDGE_SHAPE = "Wedge"
local DEFAULT_THICKNESS = 0.2
local MIN_THICKNESS = 0.05
local MAX_THICKNESS = 16
local EXTRUDE_SNAP = 0.25
local EPS = 1e-4
local MAX_PARTS = 32
local UP = Vector3.new(0, 1, 0)

local KEY_THICKNESS = { 0.1, 0.2, 0.4, 0.6, 0.8, 1, 2, 4, 8 }
local KEY_STEP = { 0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 5 }
local DIGIT_KEYS = { "1", "2", "3", "4", "5", "6", "7", "8", "9" }

local RED = Vector3.new(1, 0.2, 0.2)
local BLUE = Vector3.new(0.3, 0.7, 1)
local GREEN = Vector3.new(0.2, 0.9, 0.4)
local YELLOW = Vector3.new(1, 0.9, 0.2)
local WHITE = Vector3.new(1, 1, 1)

local FACE_AXIS = {
    Right = { 1, 1 }, Left = { 1, -1 },
    Top = { 2, 1 }, Bottom = { 2, -1 },
    Back = { 3, 1 }, Front = { 3, -1 },
}
local CORNER_SIGNS = { { 1, 1 }, { -1, 1 }, { -1, -1 }, { 1, -1 } }
local BOX_EDGES = {
    { 1, 2 }, { 2, 3 }, { 3, 4 }, { 4, 1 },
    { 5, 6 }, { 6, 7 }, { 7, 8 }, { 8, 5 },
    { 1, 5 }, { 2, 6 }, { 3, 7 }, { 4, 8 },
}

local function dot(a: vector, b: vector): number
    return a.X * b.X + a.Y * b.Y + a.Z * b.Z
end

local function len(a: vector): number
    return math.sqrt(dot(a, a))
end

local function cross(a: vector, b: vector): vector
    return Vector3.new(a.Y * b.Z - a.Z * b.Y, a.Z * b.X - a.X * b.Z, a.X * b.Y - a.Y * b.X)
end

local function normalize(a: vector): vector
    local l = len(a)
    if l < EPS then
        return a
    end
    return a / l
end

local function unitVector(axis: number, sign: number): vector
    local u = { 0, 0, 0 }
    u[axis] = sign
    return Vector3.new(u[1], u[2], u[3])
end

local function faceNormal(part: Entity, face: string): vector?
    local info = FACE_AXIS[face]
    if not info then
        return nil
    end
    return normalize(part:ToGlobalDirection(unitVector(info[1], info[2])))
end

local function faceOrigin(part: Entity, face: string): vector?
    local info = FACE_AXIS[face]
    local size = part.Size
    if not info or not size then
        return nil
    end
    local half = { size.X / 2, size.Y / 2, size.Z / 2 }
    return part:ToGlobal(unitVector(info[1], info[2] * half[info[1]]))
end

local function faceCorners(part: Entity, face: string): { vector }?
    local size = part.Size
    local info = FACE_AXIS[face]
    if not size or not info then
        return nil
    end
    local half = { size.X / 2, size.Y / 2, size.Z / 2 }
    local a = info[1]
    local u = a % 3 + 1
    local v = u % 3 + 1
    local out = {}
    for _, sgn in CORNER_SIGNS do
        local c = { 0, 0, 0 }
        c[a] = info[2] * half[a]
        c[u] = sgn[1] * half[u]
        c[v] = sgn[2] * half[v]
        table.insert(out, part:ToGlobal(Vector3.new(c[1], c[2], c[3])))
    end
    return out
end

local function boxCorners(center: vector, bx: vector, by: vector, bz: vector, size: vector): { vector }
    local hx, hy, hz = size.X / 2, size.Y / 2, size.Z / 2
    local out = {}
    for _, sy in { 1, -1 } do
        for _, sg in CORNER_SIGNS do
            table.insert(out, center + bx * (sg[1] * hx) + by * (sy * hy) + bz * (sg[2] * hz))
        end
    end
    return out
end

local function partCorners(part: Entity): { vector }
    return boxCorners(
        part.Position,
        part:ToGlobalDirection(Vector3.new(1, 0, 0)),
        part:ToGlobalDirection(Vector3.new(0, 1, 0)),
        part:ToGlobalDirection(Vector3.new(0, 0, 1)),
        part.Size
    )
end

local function line(frame: Entity, a: vector, b: vector, color: vector)
    return { Kind = "line", Part = frame, A = frame:ToLocal(a), B = frame:ToLocal(b), Color = color }
end

local function cornerLines(overlay, frame: Entity, corners: { vector }, color: vector)
    for _, e in BOX_EDGES do
        table.insert(overlay, line(frame, corners[e[1]], corners[e[2]], color))
    end
end

local function faceGrid(part: Entity, face: string, color: vector)
    return { Kind = "faceGrid", Part = part, Face = face, Step = 0, Color = color }
end

local function axisParam(event: PluginEvent, origin: vector, normal: vector, fallback: number, snap: boolean): number
    local o, d = event.RayOrigin, event.RayDirection
    local w = o - origin
    local b = dot(d, normal)
    local denom = 1 - b * b
    if math.abs(denom) < 1e-6 then
        return fallback
    end
    local t = (dot(normal, w) - b * dot(d, w)) / denom
    if snap then
        t = math.floor(t / EXTRUDE_SNAP + 0.5) * EXTRUDE_SNAP
    end
    return t
end

local WEDGE_VARIANTS = {
    { -1, 1, -1 }, { -1, 1, 1 }, { -1, -1, -1 }, { -1, -1, 1 },
    { 1, 1, -1 }, { 1, 1, 1 }, { 1, -1, -1 }, { 1, -1, 1 },
}
local wedgeVariant = 1

local function wedgeRotation(upLeg: vector, frontLeg: vector): Rotation
    local v = WEDGE_VARIANTS[wedgeVariant]
    local yAxis = upLeg * (-v[1])
    local zAxis = frontLeg * (-v[2])
    local forward = zAxis
    if v[3] < 0 then
        forward = zAxis * -1
    end
    return Rotation.lookAt(forward, yAxis)
end

local function rightTriangleWedge(r: vector, u: vector, v: vector, thickness: number)
    local legU = u - r
    local legV = v - r
    local lenU, lenV = len(legU), len(legV)
    if lenU < EPS or lenV < EPS then
        return nil
    end
    return {
        Position = r + legU * 0.5 + legV * 0.5,
        Rotation = wedgeRotation(legU / lenU, legV / lenV),
        Size = Vector3.new(thickness, lenU, lenV),
    }
end

local function triangleWedges(a: vector, b: vector, c: vector, thickness: number)
    local ab, bc, ca = len(b - a), len(c - b), len(a - c)
    local p1, p2, p3
    if ab >= bc and ab >= ca then
        p1, p2, p3 = a, b, c
    elseif bc >= ab and bc >= ca then
        p1, p2, p3 = b, c, a
    else
        p1, p2, p3 = c, a, b
    end

    local edge = p2 - p1
    local edgeLen = len(edge)
    if edgeLen < EPS then
        return {}
    end
    local foot = p1 + edge * (dot(p3 - p1, edge) / (edgeLen * edgeLen))

    local out = {}
    local w1 = rightTriangleWedge(foot, p1, p3, thickness)
    local w2 = rightTriangleWedge(foot, p2, p3, thickness)
    if w1 then table.insert(out, w1) end
    if w2 then table.insert(out, w2) end
    return out
end

local function fillWedges(points: { vector }, thickness: number)
    local out = {}
    if #points == 3 then
        out = triangleWedges(points[1], points[2], points[3], thickness)
    elseif #points == 4 then
        local p1, p2, p3, p4 = points[1], points[2], points[3], points[4]
        local first, second
        if len(p3 - p1) <= len(p4 - p2) then
            first = triangleWedges(p1, p2, p3, thickness)
            second = triangleWedges(p1, p3, p4, thickness)
        else
            first = triangleWedges(p2, p3, p4, thickness)
            second = triangleWedges(p2, p4, p1, thickness)
        end
        for _, w in first do table.insert(out, w) end
        for _, w in second do table.insert(out, w) end
    end
    return out
end

local function nearestEdge(part: Entity, face: string, point: vector)
    local corners = faceCorners(part, face)
    if not corners then
        return nil
    end
    local best, bestDist = nil, math.huge
    for i = 1, 4 do
        local a, b = corners[i], corners[i % 4 + 1]
        local ab = b - a
        local t = math.clamp(dot(point - a, ab) / dot(ab, ab), 0, 1)
        local d = len(point - (a + ab * t))
        if d < bestDist then
            bestDist = d
            best = { Part = part, A = a, B = b }
        end
    end
    return best
end

local function bridgeEdges(e1, e2): { vector }
    local direct = len(e1.A - e2.A) + len(e1.B - e2.B)
    local crossed = len(e1.A - e2.B) + len(e1.B - e2.A)
    if direct <= crossed then
        return { e1.A, e1.B, e2.B, e2.A }
    end
    return { e1.A, e1.B, e2.A, e2.B }
end

local function loft(partA: Entity, faceA: string, partB: Entity, faceB: string)
    local ca = faceCorners(partA, faceA)
    local cb = faceCorners(partB, faceB)
    if not ca or not cb then
        return nil
    end
    local bestCost, bestMap = math.huge, nil
    for _, reversed in { false, true } do
        for shift = 0, 3 do
            local map = {}
            local cost = 0
            for j = 1, 4 do
                local k
                if reversed then
                    k = (shift - (j - 1)) % 4 + 1
                else
                    k = (shift + (j - 1)) % 4 + 1
                end
                map[j] = k
                local d = ca[j] - cb[k]
                cost += dot(d, d)
            end
            if cost < bestCost then
                bestCost = cost
                bestMap = map
            end
        end
    end
    local mapped = {}
    for j = 1, 4 do
        mapped[j] = cb[bestMap[j]]
    end
    return ca, mapped
end

local function loftQuads(ca: { vector }, cb: { vector }): { { vector } }
    local quads = {}
    for j = 1, 4 do
        local n = j % 4 + 1
        table.insert(quads, { ca[j], ca[n], cb[n], cb[j] })
    end
    return quads
end

local function stairSpecs(p1: vector, p2: vector, stepHeight: number, width: number)
    local delta = p2 - p1
    local horiz = Vector3.new(delta.X, 0, delta.Z)
    local run = len(horiz)
    if run < EPS then
        return {}
    end
    local dir = horiz / run
    local rise = delta.Y
    local count = math.max(1, math.floor(math.abs(rise) / stepHeight + 0.5))
    local h = rise / count
    local runStep = run / count
    local tread = math.max(math.abs(h), 0.2)
    local side = normalize(cross(UP, dir))
    local rotation = Rotation.lookAt(dir, UP)
    local out = {}
    for i = 1, count do
        local top = p1.Y + h * i
        local flat = p1 + dir * (runStep * (i - 0.5))
        table.insert(out, {
            Position = Vector3.new(flat.X, top - tread / 2, flat.Z),
            Rotation = rotation,
            Size = Vector3.new(width, tread, runStep),
            Dir = dir,
            Side = side,
        })
    end
    return out
end

local function reflectPoint(p: vector, origin: vector, normal: vector): vector
    return p - normal * (2 * dot(p - origin, normal))
end

local function reflectDir(d: vector, normal: vector): vector
    return d - normal * (2 * dot(d, normal))
end

local function readOnlyDigit(event: PluginEvent): number?
    if event.Kind ~= "key" then
        return nil
    end
    local digit = tonumber(event.Key)
    if digit and digit >= 1 and digit <= 9 then
        return digit
    end
    return nil
end

local function joinKeys(extra: { string }): { string }
    local keys = { "Escape" }
    for _, k in extra do table.insert(keys, k) end
    for _, k in DIGIT_KEYS do table.insert(keys, k) end
    return keys
end

local function projectedHalfExtent(part: Entity, axis: vector): number
    local size = part.Size
    local x = part:ToGlobalDirection(Vector3.new(1, 0, 0))
    local y = part:ToGlobalDirection(Vector3.new(0, 1, 0))
    local z = part:ToGlobalDirection(Vector3.new(0, 0, 1))
    return (math.abs(dot(axis, x)) * size.X
        + math.abs(dot(axis, y)) * size.Y
        + math.abs(dot(axis, z)) * size.Z) * 0.5
end

local function gapBlockSpec(e1, e2)
    local direct = len(e1.A - e2.A) + len(e1.B - e2.B)
    local crossed = len(e1.A - e2.B) + len(e1.B - e2.A)
    local a1, a2 = e1.A, e1.B
    local b1, b2 = e2.A, e2.B
    if crossed < direct then b1, b2 = e2.B, e2.A end

    local edgeDeltaA = a2 - a1
    local edgeDeltaB = b2 - b1
    local edgeAxis = normalize(edgeDeltaA + edgeDeltaB)
    local edgeLength = (len(edgeDeltaA) + len(edgeDeltaB)) * 0.5
    if edgeLength < EPS then return nil end

    local gapA = b1 - a1
    local gapB = b2 - a2
    local gapVector = ((gapA + gapB) * 0.5)
    gapVector = gapVector - edgeAxis * dot(gapVector, edgeAxis)
    local gapLength = len(gapVector)
    if gapLength < EPS then return nil end
    local gapAxis = gapVector / gapLength

    local up = normalize(cross(gapAxis, edgeAxis))
    if len(up) < EPS then return nil end
    local depthA = projectedHalfExtent(e1.Part, up) * 2
    local depthB = projectedHalfExtent(e2.Part, up) * 2
    local depth = math.max(0.05, (depthA + depthB) * 0.5)
    local center = (a1 + a2 + b1 + b2) * 0.25

    return {
        Position = center,
        Rotation = Rotation.lookAt(gapAxis, up),
        Size = Vector3.new(edgeLength, depth, gapLength),
    }
end

register("operator", {
    Id = "gaptools.fill",
    Label = "Gap Fill",
    Params = {
        { Name = "Template", Type = "instance", Hidden = true },
        { Name = "PartB", Type = "instance", Hidden = true },
        { Name = "A1", Type = "Vector3", Hidden = true },
        { Name = "A2", Type = "Vector3", Hidden = true },
        { Name = "B1", Type = "Vector3", Hidden = true },
        { Name = "B2", Type = "Vector3", Hidden = true },
    },
    Execute = function(ctx: PluginContext, params)
        local edit = ctx.Edit :: PluginEdit
        local edgeA = { Part = params.Template :: Entity, A = params.A1, B = params.A2 }
        local edgeB = { Part = params.PartB :: Entity, A = params.B1, B = params.B2 }
        local spec = gapBlockSpec(edgeA, edgeB)
        if not spec then
            return false, "Gap Fill: these edges cannot form a bridge. Select two separated edges."
        end

        local bridge = edit:Copy(edgeA.Part, {
            Name = "GapFill",
            Shape = "Block",
            Mesh = "0",
            Position = spec.Position,
            Rotation = spec.Rotation,
            Size = spec.Size,
        })
        edit:Select({ bridge })
        return true
    end,
})

register("operator", {
    Id = "gaptools.merge",
    Label = "Merge Faces",
    Params = {
        { Name = "PartA", Type = "instance", Hidden = true },
        { Name = "FaceA", Type = "string", Hidden = true, Default = "Top" },
        { Name = "PartB", Type = "instance", Hidden = true },
        { Name = "FaceB", Type = "string", Hidden = true, Default = "Top" },
        { Name = "Thickness", Type = "number", Label = "Thickness", Default = DEFAULT_THICKNESS },
        { Name = "Slices", Type = "integer", Label = "Solid slices (0 = shell only)", Default = 8 },
    },
    Execute = function(ctx: PluginContext, params)
        local edit = ctx.Edit :: PluginEdit
        local partA = params.PartA :: Entity
        local partB = params.PartB :: Entity
        local ca, cb = loft(partA, params.FaceA, partB, params.FaceB)
        if not ca then
            return false, "Merge Faces: could not read the faces."
        end

        local thickness = math.clamp(params.Thickness or DEFAULT_THICKNESS, MIN_THICKNESS, MAX_THICKNESS)
        local specs = {}
        for _, quad in loftQuads(ca, cb) do
            for _, w in fillWedges(quad, thickness) do
                table.insert(specs, w)
            end
        end
        local slices = math.clamp(math.floor(params.Slices or 0), 0, 64)
        if slices > 0 then
            local centA = (ca[1] + ca[2] + ca[3] + ca[4]) / 4
            local centB = (cb[1] + cb[2] + cb[3] + cb[4]) / 4
            local depth = len(centB - centA) / slices * 1.02
            for k = 1, slices do
                local t = (k - 0.5) / slices
                local q = {}
                for j = 1, 4 do
                    q[j] = ca[j] + (cb[j] - ca[j]) * t
                end
                local cen = (q[1] + q[2] + q[3] + q[4]) / 4
                for j = 1, 4 do
                    local d = len(q[j] - cen)
                    if d > thickness * 2 then
                        q[j] = cen + (q[j] - cen) * ((d - thickness) / d)
                    end
                end
                for _, w in fillWedges(q, depth) do
                    table.insert(specs, w)
                end
            end
        end
        if #specs == 0 then
            return false, "Merge Faces: the faces touch, nothing to fill."
        end

        local created = {}
        for _, spec in specs do
            local wedge = edit:Copy(partA, {
                Name = "GapFill",
                Shape = WEDGE_SHAPE,
                Mesh = "0",
                Position = spec.Position,
                Rotation = spec.Rotation,
                Size = spec.Size,
            })
            table.insert(created, wedge)
        end
        edit:Select(created)
        return true
    end,
})

register("operator", {
    Id = "gaptools.extrude",
    Label = "Extrude",
    Params = {
        { Name = "Template", Type = "instance", Hidden = true },
        { Name = "Face", Type = "string", Hidden = true, Default = "Top" },
        { Name = "Distance", Type = "number", Label = "Distance", Default = 1 },
    },
    Execute = function(ctx: PluginContext, params)
        local edit = ctx.Edit :: PluginEdit
        local template = params.Template :: Entity
        local info = FACE_AXIS[params.Face]
        local size = template.Size
        local pos = template.Position
        local dist = params.Distance
        if not info or not size or not pos or not dist or dist < EPS then
            return false, "Extrude: nothing to extrude."
        end

        local axis = info[1]
        local half = { size.X / 2, size.Y / 2, size.Z / 2 }
        local dir = template:ToGlobalDirection(unitVector(axis, info[2]))

        local newSize = { size.X, size.Y, size.Z }
        newSize[axis] = size[axis == 1 and "X" or (axis == 2 and "Y" or "Z")] + dist

        local newPosition = pos + dir * (dist / 2)
        edit:Reshape(template, Vector3.new(newSize[1], newSize[2], newSize[3]), newPosition)
        edit:Select({ template })
        return true
    end,
})

register("operator", {
    Id = "resizealign.apply",
    Label = "ResizeAlign",
    Params = {
        { Name = "PartA", Type = "instance", Hidden = true },
        { Name = "FaceA", Type = "string", Hidden = true, Default = "Top" },
        { Name = "PartB", Type = "instance", Hidden = true },
        { Name = "FaceB", Type = "string", Hidden = true, Default = "Top" },
    },
    Execute = function(ctx: PluginContext, params)
        local edit = ctx.Edit :: PluginEdit
        local partA = params.PartA :: Entity
        local partB = params.PartB :: Entity
        local info = FACE_AXIS[params.FaceA]
        local nA = faceNormal(partA, params.FaceA)
        local nB = faceNormal(partB, params.FaceB)
        local oA = faceOrigin(partA, params.FaceA)
        local oB = faceOrigin(partB, params.FaceB)
        local size = partA.Size
        if not info or not nA or not nB or not oA or not oB or not size then
            return false, "ResizeAlign: could not read the faces."
        end

        local facing = dot(nA, nB)
        if math.abs(facing) < 0.05 then
            return false, "ResizeAlign: the target face is parallel to the push direction."
        end

        local t = dot(oB - oA, nB) / facing
        local axis = info[1]
        local dims = { size.X, size.Y, size.Z }
        dims[axis] = dims[axis] + t
        if dims[axis] < EPS then
            return false, "ResizeAlign: the part would collapse."
        end

        edit:Reshape(partA, Vector3.new(dims[1], dims[2], dims[3]), partA.Position + nA * (t / 2))
        edit:Select({ partA })
        return true
    end,
})

local redupeParams = {
    { Name = "Template", Type = "instance", Hidden = true },
    { Name = "Face", Type = "string", Hidden = true, Default = "Top" },
    { Name = "Gap", Type = "number", Label = "Gap", Default = 0 },
    { Name = "Count", Type = "integer", Label = "Copies", Default = 3 },
}

register("operator", {
    Id = "redupe.apply",
    Label = "Redupe",
    Params = redupeParams,
    Execute = function(ctx: PluginContext, params)
        local edit = ctx.Edit :: PluginEdit
        local template = params.Template :: Entity
        local info = FACE_AXIS[params.Face]
        local size = template.Size
        local pos = template.Position
        if not info or not size or not pos or not params.Count or params.Count < 1 then
            return false, "Redupe: nothing to duplicate."
        end

        local axis = info[1]
        local dims = { size.X, size.Y, size.Z }
        local step = dims[axis] + params.Gap
        if math.abs(step) < EPS then
            return false, "Redupe: the copies would overlap exactly."
        end
        local dir = template:ToGlobalDirection(unitVector(axis, info[2]))

        local created = {}
        for i = 1, math.min(params.Count, 200) do
            table.insert(created, edit:Copy(template, {
                Name = template.Name,
                Position = pos + dir * (step * i),
            }))
        end
        edit:Select(created)
        return true
    end,
})

local reflectParams = {
    { Name = "Count", Type = "integer", Hidden = true, Default = 1 },
    { Name = "Origin", Type = "Vector3", Hidden = true },
    { Name = "Normal", Type = "Vector3", Hidden = true },
}
for i = 1, MAX_PARTS do
    table.insert(reflectParams, { Name = "Part" .. i, Type = "instance", Hidden = true })
end

register("operator", {
    Id = "modelreflect.apply",
    Label = "Model Reflect",
    Params = reflectParams,
    Execute = function(ctx: PluginContext, params)
        local edit = ctx.Edit :: PluginEdit
        local origin = params.Origin
        local normal = normalize(params.Normal)
        local created = {}
        for i = 1, math.min(params.Count, MAX_PARTS) do
            local part = params["Part" .. i] :: Entity
            if part then
                local forward = part:ToGlobalDirection(Vector3.new(0, 0, 1))
                local upward = part:ToGlobalDirection(Vector3.new(0, 1, 0))
                table.insert(created, edit:Copy(part, {
                    Position = reflectPoint(part.Position, origin, normal),
                    Rotation = Rotation.lookAt(reflectDir(forward, normal), reflectDir(upward, normal)),
                }))
            end
        end
        if #created == 0 then
            return false, "Model Reflect: nothing to reflect."
        end
        edit:Select(created)
        return true
    end,
})

register("operator", {
    Id = "quickstairs.apply",
    Label = "Quick Stairs",
    Params = {
        { Name = "Template", Type = "instance", Hidden = true },
        { Name = "P1", Type = "Vector3", Hidden = true },
        { Name = "P2", Type = "Vector3", Hidden = true },
        { Name = "StepHeight", Type = "number", Label = "Step height", Default = 1 },
        { Name = "Width", Type = "number", Label = "Width", Default = 4 },
    },
    Execute = function(ctx: PluginContext, params)
        local edit = ctx.Edit :: PluginEdit
        local template = params.Template :: Entity
        local specs = stairSpecs(params.P1, params.P2, math.max(params.StepHeight, 0.05), params.Width)
        if #specs == 0 then
            return false, "Quick Stairs: the two points are straight above each other."
        end
        local created = {}
        for _, spec in specs do
            table.insert(created, edit:Copy(template, {
                Name = "Stair",
                Position = spec.Position,
                Rotation = spec.Rotation,
                Size = spec.Size,
            }))
        end
        edit:Select(created)
        return true
    end,
})

local edges = {}

local function gapOverlay(event: PluginEvent?)
    local overlay = {}
    for _, e in edges do
        table.insert(overlay, line(e.Part, e.A, e.B, RED))
    end
    local hit = event and event.Hit
    if hit and #edges < 2 then
        local hover = nearestEdge(hit.Part, hit.Face, hit.Position)
        if hover then
            table.insert(overlay, line(hover.Part, hover.A, hover.B, BLUE))
        end
    end
    if #edges == 2 then
        local quad = bridgeEdges(edges[1], edges[2])
        for i = 1, 4 do
            table.insert(overlay, line(edges[1].Part, quad[i], quad[i % 4 + 1], GREEN))
        end
    end
    return overlay
end

local function gapStatus(): string
    return string.format(
        "Gap Fill  edges %d/2  |  click one edge on each part  F/Enter: create  Z/Backspace: undo  Esc: cancel",
        #edges
    )
end

register("tool", {
    Id = "gaptools.tool",
    Label = "Gap Fill",
    Tooltip = "Select two edges to create one solid bridge",
    Icon = "icons/gapfill.svg",
    Operator = "gaptools.fill",
    Keys = { "Escape", "Return", "Backspace", "F", "Z" },
    Modal = function(ctx: PluginContext, event: PluginEvent)
        local function running(note: string?)
            local text = gapStatus()
            if note then text = note .. "  " .. text end
            return "running", gapOverlay(event), text, true
        end

        if event.Kind == "key" then
            if event.Key == "Escape" then
                local hadPicks = #edges > 0
                edges = {}
                if hadPicks then return "running", nil, "Cleared. " .. gapStatus(), true end
                return "exit"
            elseif event.Key == "Backspace" or event.Key == "Z" then
                table.remove(edges)
                return running()
            elseif event.Key == "Return" or event.Key == "F" then
                if #edges < 2 then return running("Pick two edges first.") end
                local first, second = edges[1], edges[2]
                local extra = {
                    Template = first.Part,
                    PartB = second.Part,
                    A1 = first.A,
                    A2 = first.B,
                    B1 = second.A,
                    B2 = second.B,
                }
                edges = {}
                return "confirm", nil, "Created one solid bridge.", extra
            end
        elseif event.Kind == "press" and event.Button == 1 then
            local hit = event.Hit
            if hit then
                local picked = nearestEdge(hit.Part, hit.Face, hit.Position)
                if picked then
                    if #edges >= 2 then edges = {} end
                    local first = edges[1]
                    local same = first and first.Part == picked.Part
                        and len(first.A - picked.A) < EPS and len(first.B - picked.B) < EPS
                    if not same and (not first or first.Part ~= picked.Part) then
                        table.insert(edges, picked)
                    end
                end
            end
        end
        return running()
    end,
})

register("tool", {
    Id = "gaptools.merge_tool",
    Label = "Merge Faces",
    Tooltip = "Click a face on each part, then Return to bridge them with wedges",
    Icon = "icons/merge.svg",
    Operator = "gaptools.merge",
    Keys = { "Escape", "Return", "Backspace", "M", "Z", "1", "2", "3", "4", "5", "6", "7", "8", "9" },
    Modal = function(ctx: PluginContext, event: PluginEvent)
        local function running(note: string?)
            local text = mergeStatus()
            if note then
                text = note .. "  " .. text
            end
            return "running", mergeOverlay(event), text, true
        end

        if event.Kind == "key" then
            local digit = readOnlyDigit(event)
            if digit then
                thickness = KEY_THICKNESS[digit]
                return running()
            end
            if event.Key == "Escape" then
                local hadPicks = #mergeFaces > 0
                mergeFaces = {}
                if hadPicks then
                    return "running", nil, "Cleared. " .. mergeStatus(), true
                end
                return "exit"
            elseif event.Key == "Backspace" or event.Key == "Z" then
                table.remove(mergeFaces)
                return running()
            elseif event.Key == "Return" or event.Key == "M" then
                if #mergeFaces < 2 then
                    return running("Pick two faces first.")
                end
                local extra = {
                    PartA = mergeFaces[1].Part,
                    FaceA = mergeFaces[1].Face,
                    PartB = mergeFaces[2].Part,
                    FaceB = mergeFaces[2].Face,
                    Thickness = thickness,
                    Slices = slices,
                }
                mergeFaces = {}
                return "confirm", nil, "Merged.", extra
            end
        elseif event.Kind == "wheel" then
            if event.Shift then
                slices = math.clamp(slices + (event.WheelSteps > 0 and 1 or -1), 0, 64)
            else
                thickness = math.clamp(thickness * (1.1 ^ event.WheelSteps), MIN_THICKNESS, MAX_THICKNESS)
            end
        elseif event.Kind == "press" and event.Button == 1 then
            local hit = event.Hit
            if hit and FACE_AXIS[hit.Face] then
                if #mergeFaces >= 2 then
                    mergeFaces = {}
                end
                local first = mergeFaces[1]
                if not first or first.Part ~= hit.Part then
                    table.insert(mergeFaces, { Part = hit.Part, Face = hit.Face })
                end
            end
        end

        return running()
    end,
})

local extrude = nil

local function extrudeOverlay(event: PluginEvent?)
    local overlay = {}
    if extrude then
        local half = extrude.Half
        local a = extrude.Axis
        local lo = { -half[1], -half[2], -half[3] }
        local hi = { half[1], half[2], half[3] }
        if extrude.Sign > 0 then
            lo[a] = half[a]
            hi[a] = half[a] + extrude.Distance
        else
            lo[a] = -half[a] - extrude.Distance
            hi[a] = -half[a]
        end
        table.insert(overlay, {
            Kind = "box",
            Part = extrude.Part,
            Min = Vector3.new(lo[1], lo[2], lo[3]),
            Max = Vector3.new(hi[1], hi[2], hi[3]),
            Fill = true,
            Color = GREEN,
        })
        table.insert(overlay, {
            Kind = "label",
            Part = extrude.Part,
            At = Vector3.new(hi[1], hi[2], hi[3]),
            Text = string.format("%.2f", extrude.Distance),
            Color = WHITE,
        })
    else
        local hit = event and event.Hit
        if hit then
            table.insert(overlay, faceGrid(hit.Part, hit.Face, BLUE))
        end
    end
    return overlay
end

local EXTRUDE_STATUS = "Extrude  |  press on a face and drag outward  Shift: no snapping"

register("tool", {
    Id = "gaptools.extrude_tool",
    Label = "Extrude",
    Tooltip = "Press on a face and drag to extend the selected part in place",
    Icon = "icons/extrude.svg",
    Operator = "gaptools.extrude",
    Keys = { "Escape" },
    Modal = function(ctx: PluginContext, event: PluginEvent)
        if event.Kind == "key" and event.Key == "Escape" then
            local had = extrude ~= nil
            extrude = nil
            if had then
                return "running", nil, EXTRUDE_STATUS
            end
            return "exit"
        elseif event.Kind == "press" and event.Button == 1 then
            local hit = event.Hit
            local info = hit and FACE_AXIS[hit.Face]
            local size = hit and hit.Part.Size
            if hit and info and size then
                extrude = {
                    Part = hit.Part,
                    Face = hit.Face,
                    Axis = info[1],
                    Sign = info[2],
                    Half = { size.X / 2, size.Y / 2, size.Z / 2 },
                    Origin = faceOrigin(hit.Part, hit.Face),
                    Normal = faceNormal(hit.Part, hit.Face),
                    Distance = 0,
                }
            end
        elseif event.Kind == "move" and event.Button == 1 and extrude then
            local t = axisParam(event, extrude.Origin, extrude.Normal, extrude.Distance, not event.Shift)
            extrude.Distance = math.max(t, 0)
        elseif event.Kind == "release" and extrude then
            local done = extrude
            extrude = nil
            if done.Distance > EPS then
                return "confirm", nil, "Extruded.", {
                    Template = done.Part,
                    Face = done.Face,
                    Distance = done.Distance,
                }
            end
        end
        return "running", extrudeOverlay(event), EXTRUDE_STATUS
    end,
})

local alignFaces = {}

local ALIGN_STATUS = "ResizeAlign  |  click the face to move, then the target face  Backspace: clear  Esc: cancel"

register("tool", {
    Id = "resizealign.tool",
    Label = "ResizeAlign",
    Tooltip = "Click a face, then a target face; the first part is resized to reach it",
    Icon = "icons/resizealign.svg",
    Operator = "resizealign.apply",
    Keys = { "Escape", "Backspace" },
    Modal = function(ctx: PluginContext, event: PluginEvent)
        if event.Kind == "key" and event.Key == "Escape" then
            local had = #alignFaces > 0
            alignFaces = {}
            if had then
                return "running", nil, ALIGN_STATUS
            end
            return "exit"
        elseif event.Kind == "press" and event.Button == 1 then
            local hit = event.Hit
            if hit and FACE_AXIS[hit.Face] then
                if #alignFaces == 0 then
                    table.insert(alignFaces, { Part = hit.Part, Face = hit.Face })
                elseif hit.Part ~= alignFaces[1].Part then
                    local first = alignFaces[1]
                    alignFaces = {}
                    return "confirm", nil, "Aligned.", {
                        PartA = first.Part,
                        FaceA = first.Face,
                        PartB = hit.Part,
                        FaceB = hit.Face,
                    }
                end
            end
        end

        local overlay = {}
        local first = alignFaces[1]
        if first then
            table.insert(overlay, faceGrid(first.Part, first.Face, GREEN))
        end
        local hit = event.Hit
        if hit and FACE_AXIS[hit.Face] and (not first or hit.Part ~= first.Part) then
            table.insert(overlay, faceGrid(hit.Part, hit.Face, BLUE))
        end
        return "running", overlay, ALIGN_STATUS
    end,
})

local redupe = nil
local redupeCount = 3

local function redupeStatus(): string
    return string.format(
        "Redupe  |  press on a face and drag to set the gap  Wheel/1-9: copies %d  Shift: no snapping",
        redupeCount
    )
end

local function redupeOverlay(event: PluginEvent?)
    local overlay = {}
    if redupe then
        local corners = partCorners(redupe.Part)
        local step = redupe.Size + redupe.Gap
        for i = 1, redupeCount do
            local shifted = {}
            for k, c in corners do
                shifted[k] = c + redupe.Normal * (step * i)
            end
            cornerLines(overlay, redupe.Part, shifted, GREEN)
        end
        table.insert(overlay, {
            Kind = "label",
            Part = redupe.Part,
            At = redupe.Part:ToLocal(redupe.Origin + redupe.Normal * (step * redupeCount)),
            Text = string.format("gap %.2f", redupe.Gap),
            Color = WHITE,
        })
    else
        local hit = event and event.Hit
        if hit then
            table.insert(overlay, faceGrid(hit.Part, hit.Face, BLUE))
        end
    end
    return overlay
end

register("tool", {
    Id = "redupe.tool",
    Label = "Redupe",
    Tooltip = "Press on a face and drag to repeat-duplicate the part with a gap",
    Icon = "icons/redupe.svg",
    Operator = "redupe.apply",
    Keys = { "Escape", "1", "2", "3", "4", "5", "6", "7", "8", "9" },
    Modal = function(ctx: PluginContext, event: PluginEvent)
        if event.Kind == "key" then
            local digit = readOnlyDigit(event)
            if digit then
                redupeCount = digit
                return "running", redupeOverlay(event), redupeStatus(), true
            end
            if event.Key == "Escape" then
                local had = redupe ~= nil
                redupe = nil
                if had then
                    return "running", nil, redupeStatus(), true
                end
                return "exit"
            end
        elseif event.Kind == "wheel" then
            redupeCount = math.clamp(redupeCount + (event.WheelSteps > 0 and 1 or -1), 1, 100)
        elseif event.Kind == "press" and event.Button == 1 then
            local hit = event.Hit
            local info = hit and FACE_AXIS[hit.Face]
            local size = hit and hit.Part.Size
            if hit and info and size then
                local dims = { size.X, size.Y, size.Z }
                redupe = {
                    Part = hit.Part,
                    Face = hit.Face,
                    Size = dims[info[1]],
                    Origin = faceOrigin(hit.Part, hit.Face),
                    Normal = faceNormal(hit.Part, hit.Face),
                    Gap = 0,
                    Moved = false,
                }
            end
        elseif event.Kind == "move" and event.Button == 1 and redupe then
            local t = axisParam(event, redupe.Origin, redupe.Normal, redupe.Gap, not event.Shift)
            redupe.Gap = math.max(t, -redupe.Size + EXTRUDE_SNAP)
            redupe.Moved = true
        elseif event.Kind == "release" and redupe then
            local done = redupe
            redupe = nil
            if done.Moved then
                return "confirm", nil, "Duplicated.", {
                    Template = done.Part,
                    Face = done.Face,
                    Gap = done.Gap,
                    Count = redupeCount,
                }
            end
        end
        return "running", redupeOverlay(event), redupeStatus(), true
    end,
})

local reflect = { Stage = 1, Parts = {}, Origin = nil, Normal = nil }

local function reflectStatus(): string
    if reflect.Stage == 1 then
        return string.format("Model Reflect  parts %d  |  click parts to add/remove  R/Enter: next or reflect  Esc: clear", #reflect.Parts)
    end
    if reflect.Normal then
        return "Model Reflect  |  Return: reflect  Backspace: pick another plane  Escape: back"
    end
    return "Model Reflect  |  click a face to mirror across  Escape: back"
end

local function reflectOverlay(event: PluginEvent?)
    local overlay = {}
    for _, part in reflect.Parts do
        cornerLines(overlay, part, partCorners(part), GREEN)
    end
    local hit = event and event.Hit
    if reflect.Stage == 1 then
        if hit then
            cornerLines(overlay, hit.Part, partCorners(hit.Part), BLUE)
        end
    elseif reflect.Normal then
        local frame = reflect.Parts[1]
        for _, part in reflect.Parts do
            local mirrored = {}
            for k, c in partCorners(part) do
                mirrored[k] = reflectPoint(c, reflect.Origin, reflect.Normal)
            end
            cornerLines(overlay, frame, mirrored, BLUE)
        end
    elseif hit and FACE_AXIS[hit.Face] then
        table.insert(overlay, faceGrid(hit.Part, hit.Face, BLUE))
    end
    return overlay
end

register("tool", {
    Id = "modelreflect.tool",
    Label = "Model Reflect",
    Tooltip = "Pick parts, then a face to mirror them across",
    Icon = "icons/modelreflect.svg",
    Operator = "modelreflect.apply",
    Keys = { "Escape", "Return", "Backspace", "R" },
    Modal = function(ctx: PluginContext, event: PluginEvent)
        if event.Kind == "key" then
            if event.Key == "Escape" then
                if reflect.Stage == 2 then
                    reflect.Stage = 1
                    reflect.Origin = nil
                    reflect.Normal = nil
                    return "running", reflectOverlay(event), reflectStatus(), true
                end
                local had = #reflect.Parts > 0
                reflect.Parts = {}
                if had then
                    return "running", nil, reflectStatus(), true
                end
                return "exit"
            elseif event.Key == "Backspace" then
                if reflect.Stage == 2 then
                    reflect.Origin = nil
                    reflect.Normal = nil
                else
                    table.remove(reflect.Parts)
                end
            elseif event.Key == "Return" or event.Key == "R" then
                if reflect.Stage == 1 then
                    if #reflect.Parts > 0 then
                        reflect.Stage = 2
                    end
                elseif reflect.Normal then
                    local extra = {
                        Count = #reflect.Parts,
                        Origin = reflect.Origin,
                        Normal = reflect.Normal,
                    }
                    for i, part in reflect.Parts do
                        extra["Part" .. i] = part
                    end
                    reflect = { Stage = 1, Parts = {}, Origin = nil, Normal = nil }
                    return "confirm", nil, "Reflected.", extra
                end
            end
        elseif event.Kind == "press" and event.Button == 1 then
            local hit = event.Hit
            if hit then
                if reflect.Stage == 1 then
                    local found = nil
                    for i, part in reflect.Parts do
                        if part == hit.Part then
                            found = i
                        end
                    end
                    if found then
                        table.remove(reflect.Parts, found)
                    elseif #reflect.Parts < MAX_PARTS then
                        table.insert(reflect.Parts, hit.Part)
                    end
                elseif FACE_AXIS[hit.Face] then
                    reflect.Origin = faceOrigin(hit.Part, hit.Face)
                    reflect.Normal = faceNormal(hit.Part, hit.Face)
                end
            end
        end
        return "running", reflectOverlay(event), reflectStatus(), true
    end,
})

local stairs = { Start = nil, Template = nil, Height = 1, Width = 4 }

local function stairsStatus(): string
    return string.format(
        "Quick Stairs  |  click start, then end  Wheel/1-9: step height %.2f  Shift+Wheel: width %.2f",
        stairs.Height,
        stairs.Width
    )
end

local function stairsOverlay(event: PluginEvent?)
    local overlay = {}
    local hit = event and event.Hit
    if stairs.Start and hit then
        local frame = stairs.Template
        for _, spec in stairSpecs(stairs.Start, hit.Position, stairs.Height, stairs.Width) do
            cornerLines(overlay, frame, boxCorners(spec.Position, spec.Side, UP, spec.Dir, spec.Size), BLUE)
        end
        table.insert(overlay, line(frame, stairs.Start, hit.Position, GREEN))
    end
    return overlay
end

register("tool", {
    Id = "quickstairs.tool",
    Label = "Quick Stairs",
    Tooltip = "Click a start and an end point to build stairs between them",
    Icon = "icons/quickstairs.svg",
    Operator = "quickstairs.apply",
    Keys = { "Escape", "1", "2", "3", "4", "5", "6", "7", "8", "9" },
    Modal = function(ctx: PluginContext, event: PluginEvent)
        if event.Kind == "key" then
            local digit = readOnlyDigit(event)
            if digit then
                stairs.Height = KEY_STEP[digit]
                return "running", stairsOverlay(event), stairsStatus(), true
            end
            if event.Key == "Escape" then
                local had = stairs.Start ~= nil
                stairs.Start = nil
                stairs.Template = nil
                if had then
                    return "running", nil, stairsStatus(), true
                end
                return "exit"
            end
        elseif event.Kind == "wheel" then
            local factor = 1.1 ^ event.WheelSteps
            if event.Shift then
                stairs.Width = math.clamp(stairs.Width * factor, 0.25, 64)
            else
                stairs.Height = math.clamp(stairs.Height * factor, 0.1, 16)
            end
        elseif event.Kind == "press" and event.Button == 1 then
            local hit = event.Hit
            if hit then
                if not stairs.Start then
                    stairs.Start = hit.Position
                    stairs.Template = hit.Part
                else
                    local extra = {
                        Template = stairs.Template,
                        P1 = stairs.Start,
                        P2 = hit.Position,
                        StepHeight = stairs.Height,
                        Width = stairs.Width,
                    }
                    stairs.Start = nil
                    stairs.Template = nil
                    return "confirm", nil, "Stairs built.", extra
                end
            end
        end
        return "running", stairsOverlay(event), stairsStatus(), true
    end,
})

register("operator", {
    Id = "gaptools.wedgetest",
    Label = "Wedge Test",
    Params = {
        { Name = "Template", Type = "instance", Hidden = true },
        { Name = "Position", Type = "Vector3", Hidden = true },
    },
    Execute = function(ctx: PluginContext, params)
        local edit = ctx.Edit :: PluginEdit
        local template = params.Template :: Entity
        local r = params.Position
        local spec = rightTriangleWedge(r, r + UP * 3, r + Vector3.new(3, 0, 0), 0.5)
        if not spec then
            return false, "Wedge Test: could not build the test wedge."
        end
        local wedge = edit:Copy(template, {
            Name = "WedgeTest",
            Shape = WEDGE_SHAPE,
            Mesh = "0",
            Position = spec.Position,
            Rotation = spec.Rotation,
            Size = spec.Size,
        })
        edit:Select({ wedge })
        return true
    end,
})

local function wedgeTestStatus(): string
    return string.format(
        "Wedge Test  variant %d/8  |  keys 1-8: variant  click: place a test wedge  Ctrl+Z removes it  It should fill the green triangle",
        wedgeVariant
    )
end

local function wedgeTestOverlay(event: PluginEvent?)
    local overlay = {}
    local hit = event and event.Hit
    if hit then
        local r = hit.Position
        local u = r + UP * 3
        local v = r + Vector3.new(3, 0, 0)
        table.insert(overlay, line(hit.Part, r, u, GREEN))
        table.insert(overlay, line(hit.Part, r, v, GREEN))
        table.insert(overlay, line(hit.Part, u, v, YELLOW))
        table.insert(overlay, {
            Kind = "label",
            Part = hit.Part,
            At = hit.Part:ToLocal(r),
            Text = "right angle",
            Color = WHITE,
        })
    end
    return overlay
end

register("tool", {
    Id = "gaptools.wedgetest_tool",
    Label = "Wedge Test",
    Tooltip = "Place a test wedge and compare it with the expected triangle",
    Icon = "icons/wedgetest.svg",
    Operator = "gaptools.wedgetest",
    Keys = { "Escape", "1", "2", "3", "4", "5", "6", "7", "8" },
    Modal = function(ctx: PluginContext, event: PluginEvent)
        if event.Kind == "key" then
            if event.Key == "Escape" then
                return "exit"
            end
            local digit = readOnlyDigit(event)
            if digit and digit <= 8 then
                wedgeVariant = digit
            end
        elseif event.Kind == "press" and event.Button == 1 then
            local hit = event.Hit
            if hit then
                return "confirm", nil, "Placed variant " .. wedgeVariant .. ".", {
                    Template = hit.Part,
                    Position = hit.Position,
                }
            end
        end
        return "running", wedgeTestOverlay(event), wedgeTestStatus(), true
    end,
})

local ribbonItems = {}
for _, id in {
    "gaptools.merge_tool",
    "gaptools.tool",
    "gaptools.extrude_tool",
    "resizealign.tool",
    "redupe.tool",
    "modelreflect.tool",
    "quickstairs.tool",
    "gaptools.wedgetest_tool",
} do
    if registeredTools[id] then
        table.insert(ribbonItems, id)
    end
end

plugin:Ribbon({ Group = "EzKreate Tools", Items = ribbonItems })

print("[EzKreate Tools] ready, tools: " .. #ribbonItems)
