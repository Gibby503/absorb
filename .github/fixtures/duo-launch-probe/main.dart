import 'package:flutter/material.dart';

void main() {
  runApp(
    const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: Color(0xff12314a),
        body: Center(
          child: Text(
            'Flutter ready',
            style: TextStyle(color: Colors.white, fontSize: 28),
          ),
        ),
      ),
    ),
  );
}
