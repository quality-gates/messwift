import Foundation
import SwiftSyntax
import SwiftParser
@_silgen_name("start") func start(_ i:Int)
@_silgen_name("endmark") func endmark(_ i:Int)
@_silgen_name("clearall") func clearall()
@_silgen_name("emit") func emit()
@_silgen_name("consume") func consume(_ ptr: UnsafeRawPointer)
@inline(never) func escape<T>(_ value: inout T) { withUnsafePointer(to: &value) { consume($0) } }
let path = CommandLine.arguments[1]
let src = try String(contentsOfFile:path,encoding:.utf8)
let runs = Int(CommandLine.arguments[2])!
let n = Int(CommandLine.arguments[3])!
let mode = CommandLine.arguments[4]
let calls = path.hasPrefix("chain")
let name = calls ? "step" : "next"
let pattern = calls ? "\n        .step()" : "\n        .next"
let root = src[..<src.range(of:"print(b")!.upperBound].utf8.count - 1
precondition(src.components(separatedBy:pattern).count == n+1)
let step = pattern.utf8.count
@inline(never) func materialize(_ src: String, _ count:Int, _ isCall:Bool, _ name:String, _ first:Int, _ stride:Int) -> Int {
    var sites = Set<CallSiteFact>(minimumCapacity:count)
    var facts:[CallFact] = []
    if isCall { facts.reserveCapacity(count) }
    let data = isCall ? Array(src.utf8.dropFirst(first)) : []
    let signature:CallSignature? = isCall ? CallSignature(labels:[],dispatch:.instance) : nil
    let suffix = "."+name
    for i in (0..<count).reversed() {
        let end = 1+i*stride
        sites.insert(CallSiteFact(offset:first+end+10,callSignature:signature))
        if isCall { facts.append(CallFact(name:name,qualifiedName:.expression(data[..<end],suffix:suffix),line:3,isSelfCall:false,argumentCount:0)) }
    }
    escape(&facts); escape(&sites)
    return sites.count+facts.count
}
@inline(never) func work(_ mode:String,_ text:String,_ path:String,_ n:Int,_ name:String,_ calls:Bool,_ root:Int,_ step:Int) throws -> Int {
    if mode == "actual" {
        var facts = try SourceParser.parse(source:text,path:path).get(); escape(&facts)
        return facts.referencedMemberSites.values.reduce(0) { $0 + $1.count }
    }
    var tree=Parser.parse(source:text); escape(&tree)
    let total=tree.endPosition.utf8Offset
    return total + (mode == "emit" ? materialize(text,n,calls,name,root,step) : 0)
}
let modes=["parse","emit","actual"]
let order = [[0,1,2],[2,1,0],[1,2,0],[0,2,1],[2,0,1],[1,0,2]]
let iterations=Int(CommandLine.arguments[5])!
for i in -1..<runs {
    for j in order[(i+1)%6] {
        let choice=modes[j]
        clearall()
        var count=0
        let then=DispatchTime.now().uptimeNanoseconds;let cpu=clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        start(0)
        for _ in 0..<iterations { count += try work(choice,src,path,n,name,calls,root,step) }
        endmark(0)
        let used=clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)-cpu
        let wall=DispatchTime.now().uptimeNanoseconds-then
        precondition(count==iterations*(choice == "actual" ? n : src.utf8.count+(choice == "emit" ? n*(calls ? 2:1) : 0)))
        if i>=0 { print(choice,i,iterations*n,used,wall);emit() }
    }
}
