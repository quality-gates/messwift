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
@inline(never) func materialize(_ src: String, _ count:Int, _ isCall:Bool, _ name:String, _ first:Int, _ stride:Int) -> (Set<CallSiteFact>,[CallFact]) {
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
    return (sites,facts)
}
@inline(never) func work(_ mode:String,_ text:String,_ path:String,_ n:Int,_ name:String,_ calls:Bool,_ root:Int,_ step:Int) throws -> Int {
    if mode == "actual" {
        var facts = try SourceParser.parse(source:text,path:path).get(); escape(&facts)
        return facts.referencedMemberSites.values.reduce(0) { $0 + $1.count }
    }
    var tree=Parser.parse(source:text); escape(&tree)
    let total=tree.endPosition.utf8Offset
    if mode != "emit" { return total }
    let (sites,facts) = materialize(text,n,calls,name,root,step)
    return total+sites.count+facts.count
}
struct PoolConfig {
    static let workers = Int(CommandLine.arguments[5])!
    static let mode = CommandLine.arguments[4]
    static let call = CommandLine.arguments[1].hasPrefix("chain")
    static let n = Int(CommandLine.arguments[3])!
    static let first = Int(CommandLine.arguments[6])!
    static func reference(_ src: String, _ path: String) -> Result<FileFacts, ProcessingError> {
        var tree = Parser.parse(source:src);escape(&tree)
        if mode == "poolParse" {return .success(FileFacts(path:path,module:"test"))}
        let name = call ? "step" : "next"
        let stride = call ? 16 : 14
        let (sites,facts) = materialize(src,n,call,name,first,stride)
        let fn = FunctionFacts(name:"build", ownerType:nil,ownerKey:nil,kind:.function,span:SourceSpan(file:path,beginLine:2,endLine:n+4,effectiveLines:n+3),signature:FunctionSignatureFacts(access:.internal,isStatic:false,isOverride:false,hasBody:true,returnCount:0,parameters:[]),controlFlow:.empty,usage:FunctionUsageFacts(calls:facts))
        let refs = FileReferenceFacts(referencedMemberSites:[name:sites],typeQualifiedCallSites:[:])
        return .success(FileFacts(path:path,module:"test",freeFunctions:[fn],references:refs))
    }
}
@inline(never) func pool(_ paths:[String]) throws -> Int {
    var files = ParallelFileParser.parse(paths:paths); escape(&files)
    return try files.reduce(0){s,x in s + (try x.get()).referencedMemberSites.values.reduce(0){$0+$1.count}}
}
if mode.hasPrefix("pool") {
    let w=PoolConfig.workers
    let paths=Array(repeating:path,count:Int(CommandLine.arguments[7])!)
    if mode == "poolEmit" {precondition(PoolConfig.first==root);precondition(step==(calls ? 16 : 14))}
    for i in -1..<runs {
        clearall();let then=DispatchTime.now().uptimeNanoseconds;let cpu=clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID);start(0)
        let count=try pool(paths)
        endmark(0);let used=clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)-cpu;let wall=DispatchTime.now().uptimeNanoseconds-then
        precondition(count == (mode == "poolParse" ? 0 : paths.count*n))
        if i>=0 {print("pool",w,paths.count,paths.count*n,used,wall,Double(used)/Double(wall));emit()}
    }
    exit(0)
}
