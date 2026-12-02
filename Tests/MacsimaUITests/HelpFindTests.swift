// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import MaximaKit
import Testing
@testable import MacsimaUI

@MainActor
struct HelpFindTests {
    private func find() -> HelpFind {
        let text = """
         -- Function: plot3d
                  plot3d (<expr>)

             By setting the ‘elevation’ equal to zero, a surface can be
             seen from the side.

                  (%i1) plot3d (x, [x, 0, 1],
                           [elevation,0], [ELEVATION,0])$
        """
        let find = HelpFind()
        let escaped = text.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        find.show(MaximaHelp.parse("<topic>plot3d</topic><entry><name>plot3d</name><section>Plotting</section><text>\(escaped)</text></entry>"))
        return find
    }

    @Test func findsInProseAndCodeWhateverTheCase() {
        let find = find()
        find.query = "elevation"
        #expect(find.matches.map(\.block) == [2, 3, 3])
        #expect(find.current == 0)
        find.previous()
        #expect(find.current == 2, "Previous wraps around")
        let place = find.place(of: find.matches[1])
        #expect(place.line == 1 && place.lines == 2)
        find.next()
        #expect(find.current == 0)
    }

    /// The panel shows no ‘quotes’ and joins the manual's lines.
    @Test func searchesTheTextAsShown() {
        let find = find()
        find.query = "the elevation equal"
        #expect(find.matches.count == 1)
        find.query = "can be seen"
        #expect(find.matches.count == 1)
        find.query = "azimuth"
        #expect(find.matches.isEmpty && find.current == nil)
    }

    @Test func marksTheMatches() {
        let find = find()
        find.query = "elevation"
        let marked = find.marked(entry: 0, block: 3).runs.filter { $0.backgroundColor != nil }
        #expect(marked.count == 2)
        #expect(find.marked(entry: 0, block: 0).runs.allSatisfy { $0.backgroundColor == nil })
    }

    @Test func aNewPageStartsWithoutAQuery() {
        let find = find()
        find.query = "elevation"
        find.show(HelpPage(topic: "other"))
        #expect(find.query.isEmpty && find.matches.isEmpty && find.current == nil)
    }
}
