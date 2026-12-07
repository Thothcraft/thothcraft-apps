import { useEffect, useRef } from 'react'
import cytoscape from 'cytoscape'
import type { KnowledgeGraph } from '../../../../shared/types'
import { nodeColor } from './nodeColor'

// 2D Cytoscape view of the SAME KnowledgeGraph the R3F BrainGraph renders —
// lighter than WebGL, better for dense graphs + precise label/edge reading.
// Facts Obsidian-style: force layout, colored by node type, labels on zoom.

export function BrainGraph2D(props: {
  graph: KnowledgeGraph
  centerNodeId?: string
  showAllLabels?: boolean
}): React.JSX.Element {
  const { graph, centerNodeId, showAllLabels } = props
  const hostRef = useRef<HTMLDivElement | null>(null)
  const cyRef = useRef<cytoscape.Core | null>(null)

  useEffect(() => {
    if (!hostRef.current) return
    const elements = [
      ...graph.nodes.map((n) => ({
        data: { id: n.id, label: n.label, type: n.nodeType }
      })),
      ...graph.edges
        .filter((e) => e.sourceId !== e.targetId)
        .map((e) => ({
          data: { id: e.id, source: e.sourceId, target: e.targetId, label: e.label }
        }))
    ]
    const cy = cytoscape({
      container: hostRef.current,
      elements,
      style: [
        {
          selector: 'node',
          style: {
            'background-color': (ele: cytoscape.SingularElementArgument): string =>
              nodeColor(ele.data('type'), ele.data('id') === centerNodeId),
            width: 14,
            height: 14,
            'border-width': 1.5,
            'border-color': '#0a0a0c'
          }
        },
        {
          selector: 'node[label]',
          style: {
            label: 'data(label)',
            'font-size': 9,
            color: '#d4d4d8',
            'text-valign': 'bottom',
            'text-margin-y': 5,
            'text-background-color': '#09090bcc',
            'text-background-padding': '2',
            'min-zoomed-font-size': 7
          }
        },
        {
          selector: 'edge',
          style: {
            width: 1,
            'line-color': '#3f3f4680',
            'curve-style': 'bezier',
            'target-arrow-shape': 'triangle',
            'target-arrow-color': '#3f3f46',
            'arrow-scale': 0.7
          }
        },
        {
          selector: 'edge[label]',
          style: {
            label: 'data(label)',
            'font-size': 7,
            color: '#71717a',
            'text-rotation': 'autorotate',
            'min-zoomed-font-size': 9
          }
        },
        {
          selector: 'node:selected',
          style: { 'border-color': '#38bdf8', 'border-width': 3 }
        },
        {
          selector: 'node.highlight',
          style: { 'border-color': '#38bdf8', 'border-width': 3 }
        }
      ],
      wheelSensitivity: 0.2,
      minZoom: 0.05,
      maxZoom: 4
    })
    // Hub labels always on; leaf labels only on zoom/hover unless toggled.
    if (!showAllLabels) {
      cy.style().selector('node').style('label', '').update()
      cy.nodes().forEach((n) => {
        if (n.degree(false) >= 4) n.style('label', n.data('label'))
      })
    }
    cy.on('mouseover', 'node', (e) => e.target.style('label', e.target.data('label')))
    cy.on('mouseout', 'node', (e) => {
      if (!showAllLabels && e.target.degree(false) < 4) e.target.style('label', '')
    })
    cy.layout({
      name: 'cose',
      animate: false,
      nodeRepulsion: () => 6000,
      idealEdgeLength: () => 90,
      gravity: 0.3,
      numIter: 2500
    }).run()
    if (centerNodeId) {
      const center = cy.getElementById(centerNodeId)
      if (center.nonempty()) center.addClass('highlight')
    }
    cyRef.current = cy
    return () => {
      cy.destroy()
      cyRef.current = null
    }
  }, [graph, centerNodeId, showAllLabels])

  return <div ref={hostRef} className="h-full w-full" />
}
