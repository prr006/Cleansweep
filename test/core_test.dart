import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:cleansweep/core.dart';

void main(){
 group('safety classification',(){
  test('certificates and government IDs are protected',(){
   for(final name in ['Degree Certificate.pdf','Aadhaar Card.pdf','PAN_card.jpg','passport_scan.pdf','SSC marksheet.pdf','Resume.docx']){expect(SafetyEngine.classify('/docs/$name',DateTime(2010)),Safety.red,reason:name);}
  });
  test('old academic material is review-only, never green',(){
   expect(SafetyEngine.classify('/Semester 2/Old Question Paper.pdf',DateTime(2000)),Safety.yellow);
  });
  test('unknown is not disposable',(){expect(SafetyEngine.classify('/misc/data.bin',DateTime(2001)),Safety.unknown);});
  test('development projects are protected',(){expect(SafetyEngine.classify('/work/node_modules/app/file.js',DateTime.now()),Safety.red);});
 });
 test('scanner handles isolated temporary files',()async{
  final dir=await Directory.systemTemp.createTemp('cleansweep-test-');
  try {await File('${dir.path}/a.txt').writeAsString('abc');final result=await Scanner.scan(dir.path);expect(result.files.length,1);expect(result.files.single.size,3);expect(result.errors,0);} finally {await dir.delete(recursive:true);}
 });
}
