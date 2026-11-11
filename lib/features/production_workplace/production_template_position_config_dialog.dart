import 'package:flutter/material.dart';

class ProductionTemplatePositionConfigDialog {
  static Future<Map<String,dynamic>?> show({
    required BuildContext context,
    required String itemName,
    required Map<String,dynamic> config,
    required List<Map<String,dynamic>> organizations,
    required List<Map<String,dynamic>> stores,
    required bool isProcessing,
    required bool isWriteoff,
    required String defaultOrganizationId,
  }) async {
    final multiplier=TextEditingController(text:(config['piecesPerWhole']??1).toString());
    final entry=TextEditingController(text:config['entryUnit']?.toString()??'шт');
    final output=TextEditingController(text:config['outputUnit']?.toString()??'шт');
    final defaultQty=TextEditingController(text:(config['defaultQuantity']??0).toString());
    String? org=config['organizationId']?.toString();
    if(org==null||org.isEmpty)org=defaultOrganizationId.isNotEmpty?defaultOrganizationId:null;
    String? productStore=config['productsStoreId']?.toString();if(productStore?.isEmpty??false)productStore=null;
    String? materialStore=config['materialsStoreId']?.toString();if(materialStore?.isEmpty??false)materialStore=null;
    var needs=config['needsMoySklad']!=false;
    String id(Map<String,dynamic> row){final value=row['id']?.toString();if(value!=null&&value.isNotEmpty)return value;final meta=row['meta'];if(meta is Map){final parts=(meta['href']?.toString()??'').split('/').where((e)=>e.isNotEmpty).toList();return parts.isEmpty?'':parts.last;}return '';}
    try {
      return await showDialog<Map<String,dynamic>>(context:context,builder:(dialogContext)=>StatefulBuilder(builder:(context,setState)=>AlertDialog(
        title:Text('Настройка: $itemName'),
        content:SizedBox(width:440,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
          if(!isProcessing)...[
            TextField(controller:multiplier,keyboardType:const TextInputType.numberWithOptions(decimal:true),textInputAction:TextInputAction.next,onSubmitted:(_)=>FocusScope.of(context).nextFocus(),decoration:InputDecoration(labelText:isWriteoff?'Коэффициент списания':'Кусочков / порций на одно целое изделие',helperText:isWriteoff?'Оставь 1, если количество списывается без пересчёта.':'Например, для Наполеона укажи 12.')),
            const SizedBox(height:10),
            TextField(controller:entry,decoration:const InputDecoration(labelText:'Единица ввода сотрудником',hintText:'шт')),
            const SizedBox(height:10),
            TextField(controller:output,decoration:const InputDecoration(labelText:'Единица в МойСклад',hintText:'кус.')),
          ] else const Text('Выходные товары и единицы берутся из раздела «Продукция» выбранной техкарты. Количества будут введены фактически.'),
          if(isWriteoff)...[const SizedBox(height:10),TextField(controller:defaultQty,keyboardType:const TextInputType.numberWithOptions(decimal:true),textInputAction:TextInputAction.next,onSubmitted:(_)=>FocusScope.of(context).nextFocus(),decoration:const InputDecoration(labelText:'Количество по умолчанию',helperText:'0 — спрашивать количество при каждом списании'))],
          const SizedBox(height:10),
          DropdownButtonFormField<String?>(initialValue:org,isExpanded:true,decoration:const InputDecoration(labelText:'Организация'),items:[
            const DropdownMenuItem<String?>(value:null,child:Text('Не выбрана')),
            if(org!=null&&!organizations.any((r)=>id(r)==org))DropdownMenuItem<String?>(value:org,child:Text(config['organizationName']?.toString().isNotEmpty==true?config['organizationName'].toString():'Сохранённая организация')),
            for(final row in organizations)DropdownMenuItem<String?>(value:id(row),child:Text(row['name']?.toString()??'Организация')),
          ],onChanged:(v)=>setState(()=>org=v)),
          const SizedBox(height:10),
          DropdownButtonFormField<String?>(initialValue:productStore,isExpanded:true,decoration:const InputDecoration(labelText:'Склад готовой продукции'),items:[
            const DropdownMenuItem<String?>(value:null,child:Text('Не выбран')),
            if(productStore!=null&&!stores.any((r)=>id(r)==productStore))DropdownMenuItem<String?>(value:productStore,child:Text(config['productsStoreName']?.toString().isNotEmpty==true?config['productsStoreName'].toString():'Сохранённый склад')),
            for(final row in stores)DropdownMenuItem<String?>(value:id(row),child:Text(row['name']?.toString()??'Без названия')),
          ],onChanged:(v)=>setState(()=>productStore=v)),
          if(!isWriteoff)...[const SizedBox(height:10),DropdownButtonFormField<String?>(initialValue:materialStore,isExpanded:true,decoration:const InputDecoration(labelText:'Склад материалов'),items:[
            const DropdownMenuItem<String?>(value:null,child:Text('Не выбран')),
            if(materialStore!=null&&!stores.any((r)=>id(r)==materialStore))DropdownMenuItem<String?>(value:materialStore,child:Text(config['materialsStoreName']?.toString().isNotEmpty==true?config['materialsStoreName'].toString():'Сохранённый склад')),
            for(final row in stores)DropdownMenuItem<String?>(value:id(row),child:Text(row['name']?.toString()??'Без названия')),
          ],onChanged:(v)=>setState(()=>materialStore=v))],
          if(!isProcessing)SwitchListTile(contentPadding:EdgeInsets.zero,title:const Text('Создавать документ в МойСклад'),subtitle:Text(isWriteoff?'Если выключено, позиция останется только в календаре.':'Если выключено, работу можно записать только в календарь.'),value:needs,onChanged:(v)=>setState(()=>needs=v)),
        ]))),
        actions:[TextButton(onPressed:()=>Navigator.pop(dialogContext),child:const Text('Отмена')),FilledButton(onPressed:()=>Navigator.pop(dialogContext,{
          'piecesPerWhole':multiplier.text,'defaultQuantity':defaultQty.text,'entryUnit':entry.text,'outputUnit':output.text,'organizationId':org,'productsStoreId':productStore,'materialsStoreId':materialStore,'needsMoySklad':needs,
        }),child:const Text('Сохранить'))],
      )));
    } finally {multiplier.dispose();entry.dispose();output.dispose();defaultQty.dispose();}
  }
}