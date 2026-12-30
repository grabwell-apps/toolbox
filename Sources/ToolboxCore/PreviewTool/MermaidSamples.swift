import Foundation

/// One small Mermaid diagram of each kind we draw (unit tests, the self-test and the snapshots render these).
extension PreviewSamples {
    public static let mermaid: [(kind: Mermaid.Kind, name: String, text: String)] = [
        (.flowchart, "flow", "flowchart TD\n  A[Open the file] --> B{Is it text?}\n  B -->|yes| C[Colour the code]\n  B -->|no| D([Leave it to macOS])\n"),
        (.sequence, "sequence", "sequenceDiagram\n  actor U as User\n  participant F as Finder\n  U->>F: Press Space\n  F-->>U: Preview\n"),
        (.classDiagram, "class", """
        classDiagram
          direction TD
          class Animal {
            <<abstract>>
            +String name
            +int age
            +makeSound() void
          }
          class Dog {
            +fetch() bool
          }
          class Kennel
          Animal <|-- Dog
          Animal <|-- Cat
          Kennel "1" o-- "*" Dog : houses
          Dog ..> Bone : chews
          Cat : +purr()
        """),
        (.state, "state", """
        stateDiagram-v2
          [*] --> Idle
          Idle --> Checking : file chosen
          state Checking {
            [*] --> Reading
            Reading --> Colouring
            Colouring --> [*]
          }
          Checking --> Shown
          state decide <<choice>>
          Shown --> decide
          decide --> Idle : closed
          decide --> [*] : quit
        """),
        (.er, "er", """
        erDiagram
          CUSTOMER ||--o{ ORDER : places
          ORDER ||--|{ LINE-ITEM : contains
          CUSTOMER }|..|{ DELIVERY-ADDRESS : uses
          CUSTOMER {
            string name
            string email PK
          }
          ORDER {
            int number PK
            string customer FK
          }
        """),
        (.requirement, "requirement", """
        requirementDiagram
          requirement fast_preview {
            id: 1
            text: A preview appears within a second.
            risk: medium
            verifymethod: test
          }
          element preview_core {
            type: library
          }
          preview_core - satisfies -> fast_preview
        """),
        (.c4, "c4", """
        C4Context
          title Previews in context
          Person(user, "Mac user", "Presses Space in Finder")
          System(ql, "Quick Look", "Shows previews")
          Enterprise_Boundary(b0, "This Mac") {
            System(toolbox, "PowerToys for Mac", "Draws Markdown, code and diagrams")
            SystemDb_Ext(files, "Files", "Documents on disk")
          }
          Rel(user, ql, "Presses Space")
          Rel(ql, toolbox, "Asks for a page")
          Rel(toolbox, files, "Reads", "read only")
        """),
        (.architecture, "architecture", """
        architecture-beta
          group mac(cloud)[This Mac]
          service finder(server)[Finder] in mac
          service preview(server)[Preview core] in mac
          service disk(disk)[Files] in mac
          service web(internet)[Web]
          finder:R --> L:preview
          preview:B --> T:disk
          web:L -- R:preview
        """),
        (.block, "block", """
        block-beta
          columns 3
          a["Read"] b["Colour"] c["Show"]
          d["Settings"]:3
          a --> b
          b --> c
        """),
        (.gantt, "gantt", """
        gantt
          title Release plan
          dateFormat YYYY-MM-DD
          section Build
          Previews        :done, p1, 2026-12-01, 10d
          Diagrams        :active, p2, after p1, 7d
          section Ship
          Tests           :crit, t1, after p2, 4d
          Release         :milestone, after t1, 0d
        """),
        (.pie, "pie", "pie showData\n  title Files previewed\n  \"Markdown\" : 42\n  \"Code\" : 31\n  \"Data\" : 17\n  \"Other\" : 10\n"),
        (.journey, "journey", """
        journey
          title Looking at a file
          section Find it
            Open Finder: 5: Me
            Search: 3: Me
          section Read it
            Press Space: 5: Me, Cat
            Scroll: 2: Me
        """),
        (.timeline, "timeline", """
        timeline
          title Toolbox history
          section 2026
            November : Plan : First tools
            December : Previews : Diagrams
          section 2027
            January : Release
        """),
        (.quadrant, "quadrant", """
        quadrantChart
          title Tools by effort and value
          x-axis Low effort --> High effort
          y-axis Low value --> High value
          quadrant-1 Plan
          quadrant-2 Do now
          quadrant-3 Later
          quadrant-4 Skip
          Previews: [0.3, 0.8]
          Zones: [0.7, 0.7]
          Colour picker: [0.2, 0.3]
        """),
        (.xyChart, "xy", """
        xychart-beta
          title "Previews per month"
          x-axis [Sep, Oct, Nov, Dec]
          y-axis "Previews" 0 --> 120
          bar [40, 65, 80, 110]
          line [30, 50, 75, 100]
        """),
        (.radar, "radar", """
        radar-beta
          title Tool ratings
          axis speed["Speed"], ease["Ease"], looks["Looks"], power["Power"], privacy["Privacy"]
          curve a["Previews"]{4, 5, 4, 3, 5}
          curve b["Search"]{5, 4, 3, 4, 5}
          max 5
        """),
        (.sankey, "sankey", "sankey-beta\nFiles,Markdown,40\nFiles,Code,35\nFiles,Data,25\nMarkdown,Drawn,40\nCode,Drawn,30\nCode,System,5\nData,Drawn,25\n"),
        (.treemap, "treemap", """
        treemap-beta
          "Disk"
            "Documents"
              "Reports": 30
              "Notes": 12
            "Pictures": 45
            "Apps"
              "Tools": 20
              "Games": 8
        """),
        (.packet, "packet", "packet-beta\n  title UDP header\n  0-15: \"Source port\"\n  16-31: \"Destination port\"\n  32-47: \"Length\"\n  48-63: \"Checksum\"\n  64-95: \"Data\"\n"),
        (.gitGraph, "git", """
        gitGraph
          commit id: "start"
          commit
          branch previews
          checkout previews
          commit id: "markdown"
          commit id: "diagrams" tag: "v0.1"
          checkout main
          commit
          merge previews
          commit type: HIGHLIGHT
        """),
        (.mindmap, "mindmap", """
        mindmap
          root((Toolbox))
            Previews
              Markdown
              Code
              Diagrams
            Windows
              Zones
              Always on top
            Files
              Rename
              Search
            Network
        """),
        (.kanban, "kanban", """
        kanban
          todo[To do]
            a[Draw the remaining diagram kinds]@{ priority: 'High' }
            b[Write the release notes]
          doing[Doing]
            c[Check pictures at pane size]@{ assigned: 'me', ticket: 'T-10' }
          done[Done]
            d[Flowcharts]
        """),
        (.zenuml, "zenuml", """
        zenuml
          title Showing a file
          @Actor User
          Finder
          User->Finder.select(file) {
            Preview.render(file) {
              if(text) {
                Colour.apply()
              } else {
                return system
              }
            }
          }
        """),
    ]

    public static func mermaid(_ kind: Mermaid.Kind) -> String { mermaid.first { $0.kind == kind }?.text ?? "" }
}
