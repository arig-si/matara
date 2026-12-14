import type { TreeBranch, TreeLevel, TreeNode } from '../../design-system'

export interface ShapeStation {
  id: string
  label: string
  href: string
}

export interface ShapeGroup {
  id: string
  name: string
  root: ShapeStation | null
  sends: ShapeBranch[]
  loose: ShapeBranch[]
}

export type ShapeBranch = { id: string; station: ShapeStation } | { id: string; group: ShapeGroup }

const node = (station: ShapeStation): TreeNode => ({
  id: `floor-shape-station-${station.id}`,
  label: station.label,
  link: { href: station.href },
})

const branch = (entry: ShapeBranch): TreeBranch =>
  'station' in entry
    ? { id: entry.id, node: node(entry.station) }
    : {
        id: entry.id,
        group: { ...toTree(entry.group), id: `floor-shape-group-${entry.group.id}`, label: entry.group.name },
      }

export const toTree = (group: ShapeGroup): TreeLevel => ({
  root: group.root && node(group.root),
  branchesLabel: group.root ? `${group.root.label} sends to` : undefined,
  branches: group.sends.map(branch),
  loose: group.loose.map(branch),
})
