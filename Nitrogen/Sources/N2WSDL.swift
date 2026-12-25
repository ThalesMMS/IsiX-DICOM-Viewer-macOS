/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Cocoa

/// A WSDL document. Only logs its types; the lists stay empty.
///
/// Implemented in Swift: the Objective-C name, the selectors
/// and <Horos/N2WSDL.h> are those of the former class.
@objc(N2WSDL)
public final class N2WSDL: NSObject {
    private let types = NSMutableArray(capacity: 64)
    private let messages = NSMutableArray(capacity: 64)
    private let operations = NSMutableArray(capacity: 64)
    private let portTypes = NSMutableArray(capacity: 64)
    private let bindings = NSMutableArray(capacity: 64)
    private let ports = NSMutableArray(capacity: 64)
    private let services = NSMutableArray(capacity: 64)

    @objc public override init() {
        super.init()
    }

    @objc(initWithContentsOfURL:)
    public convenience init(contentsOf url: URL) {
        self.init()

        let wsdl: XMLDocument
        do {
            wsdl = try XMLDocument(contentsOf: url, options: .nodeLoadExternalEntitiesNever)
        } catch {
            NSException.raise(.genericException, format: "[NSXMLDocument initWithContentsOfURL:] error: %@",
                              arguments: getVaList([(error as NSError).description as NSString]))
            return
        }

        for type in (try? wsdl.objects(forXQuery: "/wsdl:definitions/wsdl:types/*")) ?? [] {
            NSLog("%@", ((type as? XMLNode)?.xmlString ?? "(null)") as NSString)
        }
    }
}
