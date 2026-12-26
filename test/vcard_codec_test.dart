import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/utils/vcard_codec.dart';

void main() {
  test('vCard 3.0 往返：电话类型、生日、事件、备注', () {
    final c = Contact.create(
      displayName: '林蔚',
      nickname: '蔚蔚',
      phones: const [ContactValue('13800138000', type: 'cell'), ContactValue('028-88880000', type: 'work')],
      emails: const [ContactValue('linwei@example.com', type: 'home')],
      company: '神奇工作室',
      title: '产品经理',
      extraFields: const [
        ContactField(
          key: 'ADR',
          value: '成都市高新区 1 号',
          components: ['', '', '成都市高新区 1 号', '', '', '', ''],
          type: 'home',
        ),
      ],
      note: '喜欢徒步\n与手冲咖啡',
      birthday: const ContactDate(year: 1992, month: 3, day: 18),
      events: const [
        ContactEvent(label: '相识纪念日', date: ContactDate(year: 2018, month: 9, day: 1)),
        ContactEvent(label: '婚礼', date: ContactDate(year: 2020, month: 5, day: 20)),
      ],
    );
    final raw = VCardCodec.encode(c);
    expect(raw, contains('VERSION:3.0'));
    expect(raw, contains('BDAY:19920318'));
    expect(raw, contains('item1.X-ABDATE:20180901'));
    expect(raw, contains('item1.X-ABLabel:相识纪念日'));
    expect(raw, contains('item2.X-ABDATE:20200520'));
    expect(raw, contains('TEL;TYPE=cell:13800138000'));
    expect(raw, contains('TEL;TYPE=work:028-88880000'));

    final decoded = VCardCodec.decodeAll(VCardCodec.fold(raw));
    expect(decoded.length, 1);
    final d = decoded.first;
    expect(d.uid, c.uid);
    expect(d.displayName, '林蔚');
    expect(d.nickname, '蔚蔚');
    expect(d.phones.length, 2);
    expect(d.phones[0].type, 'cell');
    expect(d.phones[1].type, 'work');
    expect(d.emails.first.type, 'home');
    expect(d.company, '神奇工作室');
    expect(d.title, '产品经理');
    expect(d.addresses.single.displayValue, '成都市高新区 1 号');
    expect(d.note, '喜欢徒步\n与手冲咖啡');
    expect(d.birthday, const ContactDate(year: 1992, month: 3, day: 18));
    expect(d.events.length, 2);
    expect(d.events[0].label, '相识纪念日');
    expect(d.events[0].date, const ContactDate(year: 2018, month: 9, day: 1));
    expect(d.events[1].label, '婚礼');
  });

  test('无年份生日使用 1604 占位并在解析后还原为无年份', () {
    final c = Contact.create(
      displayName: '张伟',
      birthday: const ContactDate(month: 12, day: 26),
      events: const [ContactEvent(label: '结婚纪念日', date: ContactDate(month: 6, day: 1))],
    );
    final raw = VCardCodec.encode(c);
    expect(raw, contains('BDAY;X-APPLE-OMIT-YEAR=1604:16041226'));
    expect(raw, contains('item1.X-ABDATE:16040601'));
    final d = VCardCodec.decodeAll(raw).single;
    expect(d.birthday, const ContactDate(month: 12, day: 26));
    expect(d.birthday!.hasYear, isFalse);
    expect(d.events.single.date, const ContactDate(month: 6, day: 1));
  });

  test('解析群晖 Contacts 实际导出的 vCard 3.0（Apple 标签扩展）', () {
    const raw = '''BEGIN:VCARD
VERSION:3.0
FN:张 三 三
UID:c264d34e-0aba-435b-90ae-8300c1d7a905
N:三;张;三;;
NICKNAME:张三
BDAY:20261224
EMAIL;TYPE=home:shileiye@qq.com
TEL;TYPE=cell:15196666712
ADR;TYPE=home:;啊是打算大;中和镇盛世佳苑37栋;成都市;四川省;610000;中国
ORG:公司;部门
TITLE:职位
item3.X-ABDATE:20261224
item3.X-ABLabel:_\$!<Anniversary>!\$_
item4.X-ABDATE:20261225
item4.X-ABLabel:_\$!<Other>!\$_
NOTE:这个备注
END:VCARD''';
    final d = VCardCodec.decodeAll(raw).single;
    expect(d.uid, 'c264d34e-0aba-435b-90ae-8300c1d7a905');
    expect(d.displayName, '张 三 三');
    expect(d.nickname, '张三');
    expect(d.phones.single.value, '15196666712');
    expect(d.phones.single.type, 'cell');
    expect(d.emails.single.value, 'shileiye@qq.com');
    expect(d.birthday, const ContactDate(year: 2026, month: 12, day: 24));
    expect(d.events.length, 2);
    expect(d.events[0].label, '纪念日');
    expect(d.events[0].date, const ContactDate(year: 2026, month: 12, day: 24));
    expect(d.events[1].label, '重要日期');
    expect(d.note, '这个备注');
  });

  test('兼容读取 vCard 4.0 的无年份 BDAY 与 ANNIVERSARY', () {
    const raw = '''BEGIN:VCARD
VERSION:4.0
UID:uid-v4
FN:李四
BDAY:--0415
ANNIVERSARY:20180601
TEL;TYPE=work;VALUE=uri:tel:+86-28-88880000
END:VCARD''';
    final d = VCardCodec.decodeAll(raw).single;
    expect(d.uid, 'uid-v4');
    expect(d.displayName, '李四');
    expect(d.birthday, const ContactDate(month: 4, day: 15));
    expect(d.events.single.label, '纪念日');
    expect(d.events.single.date, const ContactDate(year: 2018, month: 6, day: 1));
    expect(d.phones.single.type, 'work');
  });
}
