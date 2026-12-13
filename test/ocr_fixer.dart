/*
 Dec 13, 2026
 Rewritten to accomodate many regex fixes and well as a new getAmount() routine
 */
import 'dart:io';

Future<void> main(List<String> args) async {
  if (args.length != 1) {
    print("Expected one argument, got ${args.length}");
    exit(1);
  }
  final file = File(args[0]);

  if (await file.exists()) {
    List<String> lines = await file.readAsLines();
    for (var line in lines) {
      String lowerText = line.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (lowerText.length != 0  && lowerText[0] != '#' && lowerText[0] == 'Z') {
        print('${lowerText}\n');
        //correcting OCR mistakes
        NgetAmount('total fat', lowerText);
        NgetAmount('protein', lowerText);
        NgetAmount('total carbohydrate', lowerText);
        NgetAmount('dietaryfiber', lowerText);
      }
    }
  }
}

num NgetAmount(String nuit_lbl, String nuit_tbl, [bool trailing_g = true ] ) {
  /* if the amount of nutrient is less than 1, the label could have
   * some text like this:  Total Carb. less than 1g.
   * Check for misspellings for 'less', and if found, return 1.
   */

  final pat = RegExp(nuit_lbl);
  final match = pat.firstMatch(nuit_tbl);
  if (match == null) {
    return -1;
  }
  String rest = nuit_tbl.substring(match.end);

  final less_regex = RegExp(r'\b[l1i]e[s5\$]{1,2}(?!\w)');
  if (less_regex.hasMatch(rest)) {
    return 1;
  }

  //match num'g', num'm', num' ', num' g'
  final nuit_regex = RegExp(r'[^0-9]*([0-9]+)[^0-9]{1,2}');

  String? matched_str = nuit_regex.stringMatch(rest);
  if (matched_str != null) {
    print("VVVV${nuit_lbl}=${matched_str}VVVV");

    List<String> splitted = matched_str.split('\s');
    final last_index = splitted.length -1;
    String foo = splitted[last_index];
    print("WWWWfoo=${foo}WWWW");

    //RegExp num_regex = RegExp(r'\s*[0-9]*(\.[0-9]+)?');
    RegExp num_regex = RegExp(r'\s*[0-9]+');
    RegExpMatch? match_num = num_regex.firstMatch(foo);

    String num_str = '';
    num num_amount = -1;
    if (match_num != null) {
      num matched_len = match_num.end - match_num.start;
            print("1KKKKmatch_num.end=${match_num.end}KKKK");
            print("2KKKKmatched_len=${matched_len}KKKK");
      String rest = foo.substring(match_num.end);
            print("3KKKKrest=${rest}KKKK");
            print("4KKKKrest.length=${rest.length}KKKK");
      if (rest[0] == 'g' || rest[0] == 'm') {
        //matched_str == num_str'g' : return num_str
        //matched_str == num_str'm' : return num_str
        num_str = foo.substring(0, match_num.end);
        num_amount = num.parse(num_str);
        print("AAAAstr=${num_str}; amount=${num_amount}AAAA\n");
        return num_amount;
      }
      if (rest[0] == ' ') {
        /*
        matched_str == num_str' ' :
          foo' ' :
            if len(foo) == 1 : return foo
            case len(foo) > 1 :
              if last char == 'g' return foo
              if last char != 'g':
                if foo[last] is '29046':
                  return foo[last-1]
                else
                   return foo
        */
        if (matched_len == 2) {
          num_str = foo.substring(0, match_num.end);
          num_amount = num.parse(num_str);
          print("BBBBamount=${num_amount}BBBB\n");
          return num_amount;
        } else {
          //if (foo[match_num.end] == 'g') {
          if (rest.length >= 2 && rest[0] == ' ' && rest[1] == 'g') {
            num_str = foo.substring(0, match_num.end);
            num_amount = num.parse(num_str);
            print("CCCCamount=${num_amount}CCCC\n");
            return num_amount;
          } else {
            if ('90684'.contains(foo[match_num.end-1]) == true) {
              num_str = foo.substring(0, match_num.end-1);
              num_amount = num.parse(num_str);
              print("DDDDamount=${num_amount}DDDD\n");
              return num_amount;
            } else {
              num_str = foo.substring(0, match_num.end);
              num_amount = num.parse(num_str);
              print("FFFFamount=${num_amount}FFFF\n");
              return num_amount;
            }
          }
        }
      }
    }
  }
  return -1;
}

